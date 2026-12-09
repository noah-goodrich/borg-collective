"""CLI entrypoint for `borg add` / `borg rm` / `borg backfill-repo` / `window-name` (ports cmd_add / cmd_rm in
borg.zsh; `backfill-repo` has no zsh original).

One module, three subcommands -- registry CRUD is small enough on both sides that a second file
would be ceremony. `backfill-repo` lives here rather than in `borg tidy` because it writes the
`repo` field `cmd_add` writes, and one writer of a field is easier to keep honest than two.

Deliberately NOT argparse (unlike borg_core.recon.cli): the original cmd_add/cmd_rm have zero flag
surface -- each reads only `$1` (`local ppath="${1:-$PWD}"` / `local repository="${1:-}"`) and never
references `$2` onward, so extra positional args are silently ignored, and a value like "-h" or
"--help" is treated as ordinary data (a literal path/repository name), not a flag. argparse's
positional matching would reject extra args and auto-intercept -h/--help, which are both
confirmed, real divergences from that behavior (found in adversarial review of this migration) --
so for a genuinely zero-flag command, direct `argv` indexing is the more faithful port, not a step
backward from argparse.

`add` has since gained ONE flag, `--name <name>` (see `_split_name_flag`); every other token is still data.

`add` exits 0 whenever registration succeeds, with or without a discoverable Claude session. The old zsh
cmd_add exited 1 for a brand-new repository (an accident of `set -e` tripping on its last line), which silently
broke `borg add <path> && ...`; that contract was flipped on purpose (issue #306). Real failures (a --name
that collides with a path held under another name) still exit non-zero.
"""

from __future__ import annotations

import sys
from collections.abc import Callable
from typing import NoReturn

from borg_core.registry import core, shell


def _die(message: str) -> NoReturn:
    """Print an error to stderr and exit non-zero, mirroring the zsh CLI's `die` helper."""
    print(message, file=sys.stderr)
    raise SystemExit(1)


def _basename(path: str) -> str:
    """Mirror zsh's `${path##*/}` (last path segment; empty if path ends in '/')."""
    return path.rpartition("/")[2]


def _same_path(stored: str, ppath: str) -> bool:
    """True when a stored registry path and `ppath` name one directory.

    Compared the way the registry stores them: `resolve_path` (realpath when the directory exists,
    the raw string otherwise) with trailing slashes dropped, so `/x/y/` equals `/x/y` and a symlink
    equals its target. Both sides go through it because an entry may predate realpath-on-add.
    """
    return shell.resolve_path(stored).rstrip("/") == ppath.rstrip("/")


def _path_holders(repositories: dict[str, dict], ppath: str) -> list[str]:
    """Every registered name that already holds `ppath`, in registry order.

    Usually zero or one. It is a list because the bug this check closes left twins behind: one
    path registered under two names. Checking only the first holder refused a `--name` naming the
    second, so an update of an entry that exists was reported as an attempt to add a third name.
    """
    return [
        str(key)
        for key, entry in repositories.items()
        if isinstance((entry or {}).get("path"), str) and _same_path(entry["path"], ppath)
    ]


def cmd_add(path_arg: str | None, name_arg: str | None = None) -> int:
    """`borg add [path] [--name <name>]` -- register a repository. Returns 0 once the repository is
    registered, whether or not a Claude session exists yet; failures exit non-zero via `_die`.

    The name defaults to the folder basename; `--name` overrides it (a monorepo subfolder is
    registered under a name that is not its basename). A path already registered under a DIFFERENT
    name is never added a second time: without `--name` that is a no-op (exit 0, so `|| true`
    callers and scripts stay idempotent), with a `--name` naming another entry it is an error.
    """
    ppath = shell.resolve_path(path_arg or ".")
    name = name_arg or _basename(ppath)
    repositories = shell.read_registry().get("repositories") or {}

    holders = _path_holders(repositories, ppath)
    if holders and name not in holders:
        held = ", ".join(f"'{holder}'" for holder in holders)
        if name_arg:
            _die(f"path {ppath} is already registered as {held}; not adding it as '{name_arg}'")
        print(f"Already registered as {held}: {ppath} (nothing changed)")
        return 0

    tmux_window = name if shell.tmux_window_exists(name) else None
    # An existing tmux_window is the registry's ONE window-name value (possibly a short or explicit
    # name); a re-add must not overwrite it with the repository name or None. Fresh adds are unchanged.
    existing = repositories.get(name) or {}
    keep_window = bool(existing.get("tmux_window"))

    session_id = shell.claude_latest_session_id(ppath)

    entry = core.build_add_entry(
        path=ppath,
        source="cli",
        tmux_session=shell.tmux_session_name(),
        tmux_window=tmux_window,
        session_id=session_id,
        repo=shell.git_common_dir(ppath),
    )
    if keep_window:
        entry.pop("tmux_window", None)
    shell.registry_merge(name, entry)
    print(f"Registered: {name}")

    if session_id:
        print(f"Latest session: {session_id}")
    return 0


def cmd_rm(repository: str | None) -> int:
    """`borg rm <repository>` -- unregister a repository."""
    if not repository:
        _die("usage: borg rm <repository>")
    if not shell.registry_has(repository):
        _die(f"repository '{repository}' not in registry")
    shell.registry_remove(repository)
    print(f"Removed: {repository}")
    return 0


def cmd_backfill_repo(dry_run_arg: str | None = None) -> int:
    """`borg add`'s `repo` field, filled in for entries registered before the field existed.

    THE MIGRATE PHASE, and deliberately a one-shot command rather than a lazy read. Deriving `repo`
    on demand would fork `git rev-parse` once per registry entry on every `borg link`, which is a
    cost the `--local` contract exists to bound -- that flag's whole promise is which subprocesses a
    reader pays for, pinned by subprocess count in tests/link_sweep.bats. A field written once is
    free to read forever.

    IDEMPOTENT, AND ONLY EVER FILLS A HOLE. An entry whose `repo` is already set is left alone, so
    running this twice is the same as running it once, and a hand-corrected value is never
    overwritten by a re-run. An entry whose directory is gone or is outside any git repository is
    reported and skipped -- `git_common_dir` returns None there, and writing null over null would
    be churn that makes the summary read as if work happened.

    `--dry-run` prints the same report and writes nothing, which is the only way to inspect a
    registry-wide write before taking it. It exercises the same resolution the real path does; the
    single branch between them is the `write_registry` call.
    """
    dry_run = dry_run_arg == "--dry-run"
    if dry_run_arg is not None and not dry_run:
        _die(f"borg: unknown option '{dry_run_arg}' (expected --dry-run)")

    data = shell.read_registry()
    repositories = data.get("repositories") or {}

    filled, already, skipped = 0, 0, 0
    for name in sorted(repositories):
        entry = repositories.get(name) or {}
        if entry.get("repo"):
            already += 1
            continue
        path = str(entry.get("path") or "")
        repo = shell.git_common_dir(path) if path else None
        if repo is None:
            print(f"  skip   {name}: no git repository at {path or '<no path>'}")
            skipped += 1
            continue
        entry["repo"] = repo
        repositories[name] = entry
        print(f"  fill   {name}: {repo}")
        filled += 1

    if filled and not dry_run:
        data["repositories"] = repositories
        shell.write_registry(data)

    prefix = "would fill" if dry_run else "filled"
    print(f"{prefix} {filled}, already set {already}, skipped {skipped}")
    return 0


def cmd_migrate_key(dry_run_arg: str | None = None) -> int:
    """`migrate-key [--dry-run]` -- rename the registry file's `projects` key to `repositories`.

    The CONTRACT phase of the rename drops the old key from every reader and writer, so this verb is how
    a file that still has `projects` is flipped (`borg setup` runs it).
    Idempotent and conservative: see `shell.migrate_key`. `--dry-run` reports what would happen and writes nothing.
    """
    dry_run = dry_run_arg == "--dry-run"
    if dry_run_arg is not None and not dry_run:
        _die(f"borg: unknown option '{dry_run_arg}' (expected --dry-run)")
    print(shell.migrate_key(dry_run))
    return 0


def cmd_window_name(args: list[str]) -> int:
    """`window-name <repository> [--set SHORT | --derive]` -- read or write a repository's short tmux window name.

    No flag prints the effective name: the stored `tmux_window`, or the repository name when none is
    stored. `--set SHORT` validates against the tmux session name (`$BORG_TMUX_SESSION`, default
    `borg`) and every OTHER registered repository's name and window, then writes atomically; an invalid
    name exits non-zero with the reason on stderr and writes nothing. `--derive` writes the derived
    name only when `core.needs_derivation` says the field was never customized, so an explicit
    choice survives; either way it prints the resulting name.
    """
    usage = "usage: borg window <repository> [short]  (registry: window-name <repository> [--set SHORT | --derive])"
    if not args or args[0].startswith("--"):
        _die(usage)
    repository, flags = args[0], args[1:]
    if flags and flags[0] not in ("--set", "--derive"):
        _die(f"borg: unknown option '{flags[0]}' (expected --set SHORT or --derive)")
    if flags[:1] == ["--set"] and len(flags) < 2:
        _die("borg: --set needs a value")

    repositories = shell.read_registry().get("repositories") or {}
    if repository not in repositories:
        _die(f"repository '{repository}' not in registry")
    entry = repositories[repository] or {}
    session = shell.tmux_session_name()

    if not flags:
        print(entry.get("tmux_window") or repository)
        return 0

    if flags[0] == "--set":
        short = flags[1]
        reason = core.validate_window_name(short, repository, session, repositories)
        if reason:
            _die(f"borg: {reason}")
        shell.registry_merge(repository, {"tmux_window": short})
        print(short)
        return 0

    if not core.needs_derivation(entry, repository):
        print(entry["tmux_window"])
        return 0
    derived = core.derive_window_name(repository, session, repositories)
    shell.registry_merge(repository, {"tmux_window": derived})
    print(derived)
    return 0


def cmd_ssh_agent(args: list[str]) -> int:
    """`ssh-agent <repository> [--set on|off]` -- read or write a repository's SSH agent forwarding opt-in (#488).

    No flag prints `on` or `off`. Forwarding is off unless the registry entry carries `ssh_agent: true`; `--set off`
    removes the key rather than writing false, so an entry that never opted in is byte-identical to one that opted out.
    """
    usage = "usage: ssh-agent <repository> [--set on|off]"
    if not args or args[0].startswith("--"):
        _die(usage)
    repository, flags = args[0], args[1:]
    if flags and (flags[0] != "--set" or len(flags) != 2 or flags[1] not in ("on", "off")):
        _die(usage)
    registry = shell.read_registry()
    repositories = registry.get("repositories") or {}
    if repository not in repositories:
        _die(f"repository '{repository}' not in registry")
    entry = repositories[repository] or {}
    if not flags:
        print("on" if entry.get("ssh_agent") is True else "off")
        return 0
    if flags[1] == "on":
        shell.registry_merge(repository, {"ssh_agent": True})
    else:
        repositories[repository] = {k: v for k, v in entry.items() if k != "ssh_agent"}
        shell.write_registry(registry)
    print(flags[1])
    return 0


def _split_name_flag(rest: list[str]) -> tuple[list[str], str | None]:
    """Pull `--name <n>` / `--name=<n>` out of `add`'s args; everything else stays positional.

    The one flag `add` has. Anything else (including `-h`) is still ordinary path data, per the
    module docstring. A `--name` with no value is an error rather than a silent default.
    """
    kept: list[str] = []
    name: str | None = None
    i = 0
    while i < len(rest):
        arg = rest[i]
        if arg == "--name":
            if i + 1 >= len(rest) or not rest[i + 1]:
                _die("usage: borg add [path] [--name <name>] (--name needs a value)")
            name = rest[i + 1]
            i += 2
            continue
        if arg.startswith("--name="):
            name = arg[len("--name=") :]
            if not name:
                _die("usage: borg add [path] [--name <name>] (--name needs a value)")
        else:
            kept.append(arg)
        i += 1
    return kept, name


def main(argv: list[str] | None = None) -> None:
    """Entrypoint for `python3 -m borg_core.registry.cli add|rm ...`.

    Indexes into argv directly rather than parsing flags -- see the module docstring for why.
    `args[0]` is the subcommand, `args[1]` (if present) is its one positional value; anything past
    that is silently ignored, mirroring zsh's `$1`-only reads.
    """
    args = sys.argv[1:] if argv is None else argv
    if not args:
        _die("usage: borg <add|rm> ...")
    command, rest = args[0], args[1:]
    name_arg = None
    if command == "add":
        rest, name_arg = _split_name_flag(rest)
    value = rest[0] if rest else None

    if command not in ("add", "rm", "backfill-repo", "window-name", "migrate-key", "ssh-agent"):
        _die(
            f"borg: unknown registry command '{command}' "
            "(expected add, rm, backfill-repo or window-name; also migrate-key and ssh-agent)"
        )
    if command == "window-name":
        raise SystemExit(cmd_window_name(rest))
    if command == "ssh-agent":
        raise SystemExit(cmd_ssh_agent(rest))

    handlers: dict[str, Callable[[str | None], int]] = {
        "rm": cmd_rm,
        "backfill-repo": cmd_backfill_repo,
        "migrate-key": cmd_migrate_key,
    }
    try:
        exit_code = cmd_add(value, name_arg) if command == "add" else handlers[command](value)
    except ValueError as exc:
        _die(str(exc))
    raise SystemExit(exit_code)


if __name__ == "__main__":
    main()
