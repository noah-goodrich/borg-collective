"""Install only owned preference leaves, with journaled recovery and rollback."""

from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path

from borg_core.cortex_cost import policy, storage


def fingerprint(document: dict) -> str:
    """Stable policy identity, independent of whitespace and key order."""
    return hashlib.sha256(json.dumps(document, sort_keys=True, allow_nan=False).encode()).hexdigest()


def _receipt(path: Path, target: Path) -> dict:
    saved = storage.read_json(path, missing={})
    if not saved:
        return {"schema_version": 1, "target": str(target), "before": {}, "installed": {}}
    if saved.get("schema_version") != 1 or saved.get("target") != str(target):
        raise ValueError("installation receipt belongs to another target or version")
    if saved.get("status") == "rolled_back":
        return {"schema_version": 1, "target": str(target), "before": {}, "installed": {}}
    allowed = set(
        policy.owned_leaves({"schema_version": 1, "settings": policy.DEFAULT_SETTINGS, "limits": policy.DEFAULT_LIMITS})
    )
    for field in ("before", "installed"):
        values = saved.get(field)
        if not isinstance(values, dict) or not set(values) <= allowed:
            raise ValueError("invalid installation receipt leaves")
    if not set(saved["installed"]) <= set(saved["before"]):
        raise ValueError("rollback receipt is missing original values")
    for entry in saved["before"].values():
        if not isinstance(entry, dict) or not isinstance(entry.get("present"), bool) or "value" not in entry:
            raise ValueError("invalid rollback receipt")
    return saved


def _check_pending(saved: dict, current: dict) -> None:
    if saved.get("status") != "pending":
        return
    for key, value in saved["installed"].items():
        old = saved["before"][key]
        actual = policy.lookup(current, key)
        if actual not in [(True, value), (old["present"], old["value"])]:
            raise ValueError(f"interrupted install conflicts with a later edit to {key}")


def install(document: dict, target: Path, receipt_path: Path) -> dict:
    """Merge preferences only; keep a recovery journal before touching settings."""
    checked = policy.validate(document)
    leaves = policy.owned_leaves(checked)
    # JUSTIFICATION: Path normalization is a stdlib boundary, not a domain-layer dependency.
    target = target.resolve()  # pylint: disable=clean-arch-demeter
    if target in {receipt_path.resolve(), receipt_path.with_suffix(".lock").resolve()}:
        raise ValueError("settings and receipt paths must be different")
    with storage.locked(receipt_path.with_suffix(".lock")):
        current = storage.read_json(target, missing={})
        saved = _receipt(receipt_path, target)
        _check_pending(saved, current)
        updated = copy.deepcopy(current)
        for key, value in leaves.items():
            present, old = policy.lookup(current, key)
            saved["before"].setdefault(key, {"present": present, "value": old})
            policy.assign(updated, key, True, value)
        if (
            updated == current
            and saved.get("policy_sha256") == fingerprint(checked)
            and saved.get("status") == "installed"
        ):
            return {"status": "unchanged", "target": str(target)}
        saved.update(status="pending", installed=leaves, policy_sha256=fingerprint(checked))
        storage.atomic_json(receipt_path, saved)
        # Another program does not share our lock; catch edits made while preparing the write.
        if storage.read_json(target, missing={}) != current:
            raise ValueError("settings changed during installation; no settings were overwritten")
        if updated != current:
            storage.atomic_json(target, updated)
        saved["status"] = "installed"
        storage.atomic_json(receipt_path, saved)
        return {
            "status": "installed",
            "target": str(target),
            "changed_leaves": [key for key in leaves if policy.lookup(current, key) != policy.lookup(updated, key)],
        }


def rollback(target: Path, receipt_path: Path) -> dict:
    """Restore original owned values; refuse to overwrite any later user edit."""
    # JUSTIFICATION: Path normalization is a stdlib boundary, not a domain-layer dependency.
    target = target.resolve()  # pylint: disable=clean-arch-demeter
    if target in {receipt_path.resolve(), receipt_path.with_suffix(".lock").resolve()}:
        raise ValueError("settings and receipt paths must be different")
    with storage.locked(receipt_path.with_suffix(".lock")):
        saved = _receipt(receipt_path, target)
        if not saved["installed"] or saved.get("status") == "rolled_back":
            return {"status": "unchanged"}
        current = storage.read_json(target)
        conflicts = []
        for key, value in saved["installed"].items():
            old = saved["before"][key]
            if policy.lookup(current, key) not in [(True, value), (old["present"], old["value"])]:
                conflicts.append(key)
        if conflicts:
            raise ValueError("rollback refused: later edits to " + ", ".join(conflicts))
        updated = copy.deepcopy(current)
        for key, old in saved["before"].items():
            policy.assign(updated, key, old["present"], old["value"])
        if storage.read_json(target) != current:
            raise ValueError("settings changed during rollback; no settings were overwritten")
        if updated != current:
            storage.atomic_json(target, updated)
        saved["status"] = "rolled_back"
        storage.atomic_json(receipt_path, saved)
        return {"status": "rolled_back", "target": str(target)}


def doctor(document: dict, target: Path, receipt_path: Path) -> dict:
    """Read local settings without spawning a process or collecting billing."""
    checked = policy.validate(document)
    current = storage.read_json(target, missing={})
    drift = [key for key, value in policy.owned_leaves(checked).items() if policy.lookup(current, key) != (True, value)]
    receipt = _receipt(receipt_path, target.resolve())
    return {
        "status": "drift" if drift else "defaults_match",
        "drift": drift,
        "policy_sha256": fingerprint(checked),
        "installed": receipt.get("status") == "installed",
        "inference_connection": current.get("cortexAgentConnectionName", "unset"),
        "sql_connection": current.get("sqlConnectionName", "unset"),
        "spending_enforcement": "unconfigured; preferences and turn limits are not a dollar cap",
        "coverage": "global defaults only; runtime overrides and existing sessions require launch preflight",
    }
