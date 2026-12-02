"""Validate portable preferences without reading files or invoking a model."""

from __future__ import annotations

import copy
import math
import re
from typing import Any

DEFAULT_SETTINGS = {
    "model": "claude-sonnet-4-6",
    "agentMode": "standard",
    "autoCompactThreshold": 0.2,
    "maxAgentsPerSession": 2,
    "env": {"CORTEX_THINKING_EFFORT": "medium"},
    "alwaysShowContextUsage": True,
    "contextUsageFormat": "absolute",
    "showModelInFooter": True,
    "showInferenceConnectionWhileAgentWorking": True,
}
DEFAULT_LIMITS = {"max_turns": 30, "max_worker_starts": 4, "max_retries": 1}
MODEL_PATTERN = re.compile(r"[a-z][a-z0-9.-]{2,100}\Z")


def _keys(value: Any, expected: set[str], name: str) -> dict:
    if not isinstance(value, dict) or set(value) != expected:
        raise ValueError(f"{name} must contain exactly: {', '.join(sorted(expected))}")
    return value


def _integer(value: Any, lower: int, upper: int, name: str) -> None:
    if not isinstance(value, int) or isinstance(value, bool) or not lower <= value <= upper:
        raise ValueError(f"{name} must be an integer in {lower}..{upper}")


def validate(document: Any) -> dict:
    """Return an independent validated policy; reject unknown or unsafe settings."""
    policy = _keys(document, {"schema_version", "settings", "limits"}, "policy")
    if (
        not isinstance(policy["schema_version"], int)
        or isinstance(policy["schema_version"], bool)
        or policy["schema_version"] != 1
    ):
        raise ValueError("unsupported policy schema_version; expected 1")
    settings = _keys(policy["settings"], set(DEFAULT_SETTINGS), "settings")
    model = settings["model"]
    if not isinstance(model, str) or not MODEL_PATTERN.fullmatch(model) or model.startswith("auto"):
        raise ValueError("model must be an explicit canonical model ID, never auto/inherit")
    if model in {"inherit", "opus", "sonnet", "haiku"}:
        raise ValueError("model aliases are not portable; use a canonical model ID")
    if settings["agentMode"] not in ("standard", "code"):
        raise ValueError("agentMode must be standard or code")
    threshold = settings["autoCompactThreshold"]
    if type(threshold) not in (int, float) or not math.isfinite(threshold) or not 0.2 <= threshold <= 0.99:
        raise ValueError("autoCompactThreshold must be a fraction in 0.2..0.99")
    _integer(settings["maxAgentsPerSession"], 1, 20, "maxAgentsPerSession")
    effort = _keys(settings["env"], {"CORTEX_THINKING_EFFORT"}, "settings.env")
    if effort["CORTEX_THINKING_EFFORT"] not in ("minimal", "low", "medium", "high", "xhigh", "max"):
        raise ValueError("unsupported thinking effort")
    if settings["contextUsageFormat"] not in ("absolute", "relative"):
        raise ValueError("contextUsageFormat must be absolute or relative")
    for key in ("alwaysShowContextUsage", "showModelInFooter", "showInferenceConnectionWhileAgentWorking"):
        if not isinstance(settings[key], bool):
            raise ValueError(f"{key} must be boolean")
    limits = _keys(policy["limits"], set(DEFAULT_LIMITS), "limits")
    _integer(limits["max_turns"], 1, 200, "max_turns")
    _integer(limits["max_worker_starts"], 0, 20, "max_worker_starts")
    _integer(limits["max_retries"], 0, 1, "max_retries")
    return copy.deepcopy(policy)


def owned_leaves(policy: dict) -> dict[str, Any]:
    """Flatten just the leaves this installer owns; connections are never owned."""
    settings = validate(policy)["settings"]
    result = {key: value for key, value in settings.items() if key != "env"}
    result["env.CORTEX_THINKING_EFFORT"] = settings["env"]["CORTEX_THINKING_EFFORT"]
    return result


def lookup(document: dict, key: str) -> tuple[bool, Any]:
    """Read an owned leaf while distinguishing absent from an explicit null."""
    node = document
    parts = key.split(".")
    for part in parts[:-1]:
        node = node.get(part, {})
        if not isinstance(node, dict):
            raise ValueError(f"{parts[0]} must be an object")
    return parts[-1] in node, node.get(parts[-1])


def assign(document: dict, key: str, present: bool, value: Any = None) -> None:
    """Set/remove one leaf without replacing its containing object."""
    node = document
    parts = key.split(".")
    for part in parts[:-1]:
        node = node.setdefault(part, {})
        if not isinstance(node, dict):
            raise ValueError(f"{parts[0]} must be an object")
    if present:
        node[parts[-1]] = copy.deepcopy(value)
    else:
        node.pop(parts[-1], None)
    if parts[0] == "env" and document.get("env") == {}:
        document.pop("env", None)
