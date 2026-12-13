"""`borg checkpoint-prepare [--session <id>] [--cwd <dir>]` -- print every mechanical input /borg-link-up needs.

One plain-text document on stdout, and EXIT 0 ALWAYS (the one exception is `--plan-path`, which prints the plan
path or nothing: exit 0 for "no plan", non-zero with nothing on stdout on an error, never the document). The
consumer is a skill's load-time injection, where any
non-zero exit aborts the whole skill invocation before the model sees it, so every failure -- including a bad
argument and a crash in this module -- is reported as a field of the document, never as an exit code. The format
and its bounds are specified in docs/plans/assimilated/2026-10-14-link-up-prepare.md and built by `prepare.py`.

Writes nothing, anywhere. Run it as often as you like.
"""

from __future__ import annotations

import argparse
import contextlib
import io
import os
import sys

from borg_core.checkpoint import prepare, prepare_shell


def _parse(argv: list[str] | None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="borg checkpoint-prepare", description=__doc__.splitlines()[0])
    parser.add_argument("--session", default="", help="session id for the checkpoint name (default: the environment)")
    parser.add_argument("--cwd", default="", help="directory to prepare for (default: the current directory)")
    parser.add_argument(
        "--plan-path",
        action="store_true",
        help="print only the repository's resolved plan path (empty when there is no plan), not the document",
    )
    return parser.parse_args(argv)


def parse_quietly(argv: list[str] | None, quiet_stdout: bool = False) -> argparse.Namespace | str:
    """The parsed arguments, or the parser's complaint as a string. argparse's usage text goes nowhere.

    `quiet_stdout` also swallows stdout, where `--help` prints its usage: a plan-mode caller captures stdout AS the plan
    path. Outside plan mode `--help` prints its usage as argparse does, and exits 0."""
    errors = io.StringIO()
    out = io.StringIO() if quiet_stdout else sys.stdout
    try:
        with contextlib.redirect_stderr(errors), contextlib.redirect_stdout(out):
            return _parse(argv)
    except SystemExit as exit_:
        if exit_.code == 0 and not quiet_stdout:
            raise
        # JUSTIFICATION: stdlib StringIO/str accessors on a buffer this function just created, not a layer reach.
        lines = errors.getvalue().strip().splitlines()  # pylint: disable=clean-arch-demeter
        return lines[-1] if lines else "unparseable"


def _names_plan_path(token: str) -> bool:
    """True when `token` is `--plan-path` or an unambiguous argparse abbreviation of it, with or without `=value`.

    `--p` is the shortest: `--plan-path` is the only option that starts with it."""
    name = token.split("=", 1)[0]
    return len(name) >= len("--p") and "--plan-path".startswith(name)


def build(args: argparse.Namespace | str) -> str:
    """The document for the parsed `args` (or the parse error). Never raises: a failure is a skeleton document."""
    try:
        if isinstance(args, str):
            return prepare.skeleton(f"bad arguments: {args}")
        return prepare.render(prepare_shell.gather(args.cwd, args.session))
    # JUSTIFICATION: the exit-0-always contract; a crash here must reach the skill as a field, not an exit code.
    except Exception as exc:  # pylint: disable=broad-exception-caught
        return prepare.skeleton(f"internal error: {type(exc).__name__}: {exc}")


def plan_path_run(args: argparse.Namespace | str) -> tuple[str, str, int]:
    """`(stdout, stderr, exit code)` for `--plan-path`: the resolved path, or nothing.

    Never the skeleton document: a caller captures this stdout AS the plan path, so a failure must be an empty stdout
    and a non-zero exit, and "no plan" is an empty stdout and exit 0. A bad argument exits 2, a crash exits 1."""
    if isinstance(args, str):
        return "", f"borg checkpoint-prepare: bad arguments: {args}\n", 2
    try:
        plan = prepare_shell.resolved_plan(args.cwd)
    # JUSTIFICATION: a crash must become a non-zero exit with an empty stdout, never a path and never the skeleton.
    except Exception as exc:  # pylint: disable=broad-exception-caught
        return "", f"borg checkpoint-prepare --plan-path: internal error: {type(exc).__name__}: {exc}\n", 1
    return (plan + "\n" if plan else ""), "", 0


def _to_bytes(text: str) -> bytes:
    return text.encode("utf-8", errors="replace")


def main(argv: list[str] | None = None) -> int:
    """Print the document. Returns 0 on every path, including a closed pipe, except `--plan-path` errors."""
    given = sys.argv[1:] if argv is None else argv
    code = 0
    # Dispatch on what argparse parsed, not on the spelling: it accepts an abbreviation (`--plan`), which must reach
    # plan mode too, never print the whole document to a caller that captures stdout as a path. An unparseable
    # argument list that names the flag, or an unambiguous abbreviation of it, stays in plan mode so its error is the
    # plan-path error (exit 2, nothing on stdout).
    parsed = parse_quietly(given, quiet_stdout=any(_names_plan_path(token) for token in given))
    if (isinstance(parsed, str) and any(_names_plan_path(token) for token in given)) or (
        not isinstance(parsed, str) and parsed.plan_path
    ):
        text, err, code = plan_path_run(parsed)
        if err:
            print(err, end="", file=sys.stderr)
    else:
        text = build(parsed)
    data = _to_bytes(text)
    try:
        # JUSTIFICATION: the binary half of stdout, so the encoding never depends on the locale; stdlib, not a layer.
        sys.stdout.buffer.write(data)  # pylint: disable=clean-arch-demeter
        # JUSTIFICATION: same stream as the line above.
        sys.stdout.buffer.flush()  # pylint: disable=clean-arch-demeter
    except OSError:
        # The reader went away (BrokenPipeError is an OSError). Python would otherwise print a traceback to stderr
        # at interpreter exit when it flushes the dead pipe.
        with contextlib.suppress(OSError):
            # JUSTIFICATION: stdlib file descriptor of the stream above, not a layer reach.
            stdout_fd = sys.stdout.fileno()  # pylint: disable=clean-arch-demeter
            os.dup2(os.open(os.devnull, os.O_WRONLY), stdout_fd)
    return code


if __name__ == "__main__":
    sys.exit(main())
