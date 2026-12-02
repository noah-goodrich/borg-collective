"""Script-only cost operations; only the explicit run command starts Cortex."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from borg_core.cortex_cost import billing, execution, install, journal, policy, storage


def parser() -> argparse.ArgumentParser:
    """Build the CLI without reading local state."""
    root = argparse.ArgumentParser(prog="borg cortex")
    # JUSTIFICATION: argparse subparser construction is a stdlib API, not domain traversal.
    commands = root.add_subparsers(dest="command", required=True)  # pylint: disable=clean-arch-demeter
    # JUSTIFICATION: argparse subparser construction is a stdlib API, not domain traversal.
    policy_parser = commands.add_parser("policy", help="validate, install, or roll back portable preferences")  # pylint: disable=clean-arch-demeter
    policy_parser.add_argument("action", choices=["check", "install", "rollback"])
    # JUSTIFICATION: argparse subparser construction is a stdlib API, not domain traversal.
    launch = commands.add_parser("run", help="start one explicitly bounded Cortex session")  # pylint: disable=clean-arch-demeter
    launch.add_argument("--cwd", type=Path, default=Path.cwd())
    launch.add_argument("--model", default="")
    launch.add_argument("--effort", default="")
    launch.add_argument("--allow-premium", action="store_true")
    launch.add_argument("--resume", default="")
    launch.add_argument("--code", action="store_true")
    launch.add_argument("--dry-run", action="store_true")
    # JUSTIFICATION: argparse subparser construction is a stdlib API, not domain traversal.
    commands.add_parser("wake-check", help="exit nonzero when unattended resumption is disabled")  # pylint: disable=clean-arch-demeter
    # JUSTIFICATION: argparse subparser construction is a stdlib API, not domain traversal.
    spend = commands.add_parser("spend", help="display cached billing, or explicitly collect via SQL")  # pylint: disable=clean-arch-demeter
    spend.add_argument("--collect", action="store_true")
    spend.add_argument("--config", type=Path)
    spend.add_argument("--cache", type=Path)
    # JUSTIFICATION: argparse subparser construction is a stdlib API, not domain traversal.
    receipt = commands.add_parser("journal", help="record/check scripted batch operations without inference")  # pylint: disable=clean-arch-demeter
    receipt.add_argument("action", choices=["record", "pending"])
    receipt.add_argument("--file", type=Path, required=True)
    receipt.add_argument("--operation", default="")
    receipt.add_argument("--digest", default="")
    receipt.add_argument("--status", default="started")
    receipt.add_argument("--artifact", default="")
    receipt.add_argument("--expected", type=Path)
    for command in (
        policy_parser,
        # JUSTIFICATION: argparse subparser construction is a stdlib API, not domain traversal.
        commands.add_parser("doctor", help="report local drift and enforcement gaps"),  # pylint: disable=clean-arch-demeter
        launch,
    ):
        command.add_argument("--policy", type=Path)
        command.add_argument("--settings", type=Path)
        command.add_argument("--receipt", type=Path)
    return root


def execute(args: argparse.Namespace) -> dict:
    """Dispatch only the explicit operation the caller requested."""
    paths = storage.locations()
    if args.command == "wake-check":
        return {"status": "allowed" if execution.wake_allowed(Path.cwd(), paths["state"]) else "blocked"}
    if args.command == "spend":
        command = billing.collect if args.collect else billing.report
        return command(args.config or paths["billing_config"], args.cache or paths["state"] / "billing.json")
    if args.command == "journal":
        return _journal(args)
    return _settings_command(args, paths)


def _settings_command(args: argparse.Namespace, paths: dict[str, Path]) -> dict:
    target = args.settings or paths["settings"]
    receipt = args.receipt or paths["receipt"]
    if args.command == "policy" and args.action == "rollback":
        return install.rollback(target, receipt)
    document = policy.validate(storage.read_json(args.policy or paths["policy"]))
    if args.command == "doctor":
        return install.doctor(document, target, receipt)
    if args.command == "run":
        prepared = execution.prepare(
            document,
            target,
            args.cwd,
            model=args.model,
            effort=args.effort,
            premium=args.allow_premium,
            resume=args.resume,
            code=args.code,
        )
        if args.dry_run:
            return prepared
        print(json.dumps(prepared, sort_keys=True), flush=True)
        return {"status": "exited", "exit_code": execution.run(prepared, paths["state"], resume=args.resume)}
    if args.action == "check":
        return {
            "status": "valid",
            "policy_sha256": install.fingerprint(document),
            "model_availability": "not checked; explicit model selection must succeed at launch",
        }
    return install.install(document, target, receipt)


def _journal(args: argparse.Namespace) -> dict:
    if args.action == "record":
        return journal.record(args.file, args.operation, args.digest, args.status, args.artifact)
    if not args.expected:
        raise ValueError("journal pending requires --expected containing operation/digest pairs")
    return journal.pending(args.file, storage.read_json(args.expected))


def main(argv: list[str] | None = None) -> int:
    """Emit machine-readable output; never include file contents in an error."""
    args = parser().parse_args(argv)
    try:
        result = execute(args)
    except (OSError, ValueError) as exc:
        print(json.dumps({"status": "error", "message": str(exc)}), file=sys.stderr)
        return 2
    print(json.dumps(result, sort_keys=True, allow_nan=False))
    if "exit_code" in result:
        return int(result["exit_code"])
    return 1 if result.get("status") in {"drift", "blocked", "degraded", "uncollected"} else 0


if __name__ == "__main__":
    sys.exit(main())
