"""Conservative bounded launches; unverified worker routes remain disabled."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import uuid
from pathlib import Path

from borg_core.cortex_cost import install, policy, storage

UUID_PATTERN = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\Z")
DISABLED_TOOLS = ["Task", "task", "SpawnTeammate", "spawn_teammate", "TeamCreate", "team_create"]
REQUIRED_FLAGS = ["--model", "--effort", "--max-turns", "--disallowed-tools", "--only-explicit-profiles"]


def conflicts(cwd: Path, env: dict[str, str], settings: dict, document: dict) -> list[str]:
    """Reject ambiguous overrides without pretending to reproduce Cortex's resolver."""
    found = []
    for key in (
        "CORTEX_AGENT_MODEL",
        "CORTEX_THINKING_EFFORT",
        "CORTEX_AGENT_SUMMARIZATION_TRIGGER_THRESHOLD",
        "CORTEX_ENABLE_1M_CONTEXT",
        "CORTEX_CODE_EXPERIMENTAL_FEATURES",
        "CORTEX_MAX_ITERATIONS",
    ):
        if env.get(key):
            found.append(f"environment:{key}")
    if settings.get("defaultProfile") or settings.get("agentProfile"):
        found.append("settings:profile (use a profile-free bounded session)")
    for key in (
        "CORTEX_AGENT_MODEL",
        "CORTEX_AGENT_SUMMARIZATION_TRIGGER_THRESHOLD",
        "CORTEX_ENABLE_1M_CONTEXT",
        "CORTEX_CODE_EXPERIMENTAL_FEATURES",
        "CORTEX_MAX_ITERATIONS",
    ):
        if settings.get("env", {}).get(key):
            found.append(f"settings.env:{key}")
    owned = policy.owned_leaves(document)
    for directory in (cwd.resolve(), *cwd.resolve().parents):
        for folder in (".cortex", ".claude"):
            for name in ("settings.json", "settings.local.json"):
                source = directory / folder / name
                if source.is_file():
                    _project_conflicts(source, owned, found)
    return found


def _project_conflicts(source: Path, owned: dict, found: list[str]) -> None:
    settings = storage.read_json(source)
    for key, expected in owned.items():
        present, value = policy.lookup(settings, key)
        if present and value != expected:
            found.append(f"{source}:{key}")
    for key in ("defaultProfile", "agentProfile"):
        if settings.get(key):
            found.append(f"{source}:{key}")
    for key in (
        "CORTEX_AGENT_MODEL",
        "CORTEX_AGENT_SUMMARIZATION_TRIGGER_THRESHOLD",
        "CORTEX_ENABLE_1M_CONTEXT",
        "CORTEX_CODE_EXPERIMENTAL_FEATURES",
        "CORTEX_MAX_ITERATIONS",
    ):
        if settings.get("env", {}).get(key):
            found.append(f"{source}:env.{key}")


# JUSTIFICATION: Explicit CLI launch options are independent and keyword-only; retain their names at this boundary.
def prepare(  # pylint: disable=too-many-arguments
    document: dict,
    settings_path: Path,
    cwd: Path,
    *,
    model: str = "",
    effort: str = "",
    premium: bool = False,
    resume: str = "",
    code: bool = False,
) -> dict:
    """Produce reviewed argv only; checking a launch invokes no subprocess or model."""
    document = policy.validate(document)
    settings = storage.read_json(settings_path)
    if not cwd.is_dir():
        raise ValueError("working directory does not exist")
    overrides = conflicts(cwd, dict(os.environ), settings, document)
    drift = [
        key for key, value in policy.owned_leaves(document).items() if policy.lookup(settings, key) != (True, value)
    ]
    if drift or overrides:
        raise ValueError(
            "bounded launch refused; install/check policy and resolve overrides: " + ", ".join(drift + overrides)
        )
    selected_model = model or document["settings"]["model"]
    selected_effort = effort or document["settings"]["env"]["CORTEX_THINKING_EFFORT"]
    selected = {
        **document,
        "settings": {
            **document["settings"],
            "model": selected_model,
            "env": {"CORTEX_THINKING_EFFORT": selected_effort},
        },
    }
    policy.validate(selected)
    if (model or effort) and not premium:
        raise ValueError("model/effort exceptions require --allow-premium for this launch only")
    if resume and not UUID_PATTERN.fullmatch(resume):
        raise ValueError("resume requires an exact session UUID")
    argv = [
        "--config",
        str(settings_path.resolve()),
        "--workdir",
        str(cwd.resolve()),
        "--model",
        selected_model,
        "--effort",
        selected_effort,
        "--max-turns",
        str(document["limits"]["max_turns"]),
        "--mode",
        "code" if code else document["settings"]["agentMode"],
        "--only-explicit-profiles",
        "--disallowed-tools",
        *DISABLED_TOOLS,
    ]
    if resume:
        argv.extend(["--resume", resume])
    return {
        "argv": argv,
        "policy_sha256": install.fingerprint(document),
        "inference_connection": settings.get("cortexAgentConnectionName", "unset"),
        "coverage": "bounded main session; workers disabled pending live admission-hook verification",
        "limits": document["limits"],
        "resume": resume,
        "premium_exception": premium,
        "auto_wake": "disabled",
        "model_availability": "server validates explicit model; no fallback requested",
    }


def verify_binary(binary: str) -> str:
    """Check installed CLI flags without starting an inference session."""
    resolved = shutil.which(binary)
    if not resolved:
        raise ValueError("Cortex CLI not found on PATH")
    result = subprocess.run([resolved, "--help"], capture_output=True, text=True, timeout=20, check=False)
    if result.returncode or any(flag not in result.stdout for flag in REQUIRED_FLAGS):
        raise ValueError("installed Cortex CLI lacks required bounded-launch flags; update Cortex")
    return resolved


def run(prepared: dict, state: Path, *, resume: str = "") -> int:
    """Launch exactly once; never retry or auto-resume a metered process."""
    binary = verify_binary("cortex")
    job_id = resume or str(uuid.uuid4())
    job_path = state / "jobs" / f"{job_id}.json"
    argv = list(prepared["argv"])
    if not resume:
        argv.extend(["--session-id", job_id])
    with storage.locked(job_path.with_suffix(".lock")):
        previous = storage.read_json(job_path, missing={})
        if previous.get("status") in {"cost_stopped", "completed"}:
            raise ValueError("job is stopped, completed, or already running; start a new explicitly authorized job")
        job = {
            "schema_version": 1,
            "session_id": job_id,
            "status": "running",
            "policy_sha256": prepared["policy_sha256"],
            "auto_wake": False,
            "worker_admission": "disabled",
            "attempt": previous.get("attempt", 0) + 1,
        }
        storage.atomic_json(job_path, job)
        environment = dict(os.environ, BORG_CORTEX_BOUNDED="1", BORG_CORTEX_JOB_ID=job_id)
        try:
            result = subprocess.run([binary, *argv], env=environment, check=False)
            job["status"] = "exited" if result.returncode == 0 else "failed"
            return_code = result.returncode
        except KeyboardInterrupt:
            job["status"], return_code = "paused", 130
        except OSError:
            job["status"], return_code = "failed", 2
        storage.atomic_json(job_path, job)
        return return_code


def wake_allowed(cwd: Path, state: Path) -> bool:
    """A policy-managed machine requires explicit resumption; legacy machines retain behavior."""
    del cwd
    # No paid call can establish whether an earlier stop is safe to resume. Installed policy is the opt-in boundary.
    receipt = storage.read_json(state / "installation.json", missing={})
    return not receipt or receipt.get("status") == "rolled_back"
