"""stdlib argparse CLI entrypoint for `borg link`.

THREE MODES, NOT FOUR: `--json`, `--porcelain`, and the one human document. `--deep` collapsed into
repository scope in AC2 and is now parsed and ignored (see `_build_parser`). Renders through
render.py, which is a pure function of the document this module builds -- unlike
borg_core/recon/cli.py:71, the wall clock is read ONCE in the shell tier (shell.now_epoch()) and
threaded through every derived field; a second `datetime.now()` call in this file would be the exact
layering smell borg_core/link/shell.py:44-52 names and refuses.

`--render-document` IS NOT A FOURTH MODE. It builds no document at all -- it reads one that has
already been built off stdin and prints it through the same `render.document`. See
`_render_document_from_stdin` for why that seam exists and why it is not a branch inside `_run`.
"""

from __future__ import annotations

import argparse
import functools
import json as jsonlib
import os
import sys
from collections.abc import Mapping
from typing import NoReturn

from borg_core.compass import shell as compass_shell
from borg_core.link import arrival, core, facts_shell, grid, headlog, overlay, picture, render, shell, worktree
from borg_core.nextpick import cli as nextpick_cli
from borg_core.nextpick import core as nextpick_core
from borg_core.nextpick import shell as nextpick_shell
from borg_core.recall import retro
from borg_core.recon import core as recon_core


class RepositoryNotFound(Exception):
    """Raised by `_focus` when the requested repository is not in the registry.

    `_focus` does NOT call a `_die*` helper itself -- it sits two frames deep inside `_document()`,
    which is shared by all four modes and must stay mode-agnostic. The single exception boundary in
    `_run`/`main` is the only place that already knows which mode is running, and therefore the only
    place allowed to decide which `_die*` format applies.
    """

    def __init__(self, repository: str):
        super().__init__(repository)
        self.repository = repository


def _die_json(message: str) -> NoReturn:
    """The `--json` failure shape: `borg link: {message}` on stderr, no ANSI. Correct for a machine
    consumer -- unchanged from Phase 2."""
    print(f"borg link: {message}", file=sys.stderr)
    raise SystemExit(1)


def _color_enabled(environ: Mapping[str, str]) -> bool:
    """Whether human output may carry ANSI: False when NO_COLOR is set to a NON-EMPTY value.

    https://no-color.org: "when present and not an empty string". An unset or empty NO_COLOR keeps
    colour, and its VALUE is irrelevant (`NO_COLOR=0` still turns colour off). THE ONLY PLACE THE
    FLAG IS READ on the Python side: `main` calls this once and hands the answer down, so `picture.py`
    and `render.py` stay free of the environment. `--json` and `--porcelain` never consult it.
    """
    return not environ.get("NO_COLOR")


def _die_human(message: str, color: bool = True) -> NoReturn:
    """The three human modes' failure shape, reproducing zsh's `die` helper byte for byte
    (borg.zsh:31): `\\033[0;31m▸ ERROR:\\033[0m {message}` on stderr, exit 1, zero bytes on stdout.
    With `color` off (NO_COLOR) the same line without the two SGR sequences, exactly as zsh's `die` prints it.
    """
    line = f"\033[0;31m▸ ERROR:\033[0m {message}"
    print(line if color else picture.plain(line), file=sys.stderr)
    raise SystemExit(1)


def _focus(repository: str, registry: dict, now_epoch: int) -> dict | None:
    """The `focus` block for a requested repository, or None when no repository was given.

    Looks `repository` up in the FULL overlaid registry (NOT the --all-filtered map), so
    `borg link --json <archived-repository>` behaves like `borg link <archived-repository>` does today.
    Raises RepositoryNotFound on a miss rather than dying itself -- see RepositoryNotFound's docstring.
    """
    if not repository:
        return None
    repositories = registry.get("repositories") or {}
    entry = repositories.get(repository)
    if entry is None:
        raise RepositoryNotFound(repository)
    # THE DIRECTORY'S OWN SOURCE, RESOLVED ONCE, HERE, and the two checkpoint reads share it. It used to be the
    # repo-group union (`core.repo_sources`), which made a worktree's page print a sibling's latest checkpoint
    # and summary (Noah's report from borg-probes, 2026-10-13). A page about one directory reads that
    # directory; resolving it inside each reader would also let the list and the head disagree if the registry
    # changed between the two calls.
    sources = worktree.own_source(repository, repositories)
    checkpoints = shell.read_checkpoints(sources)
    return {
        "name": repository,
        "entry": core.public_entry(entry, now_epoch),
        # ADDITIVE: what git says this directory is (worktree | checkout | directory), its branch, and the
        # repository it is a worktree of. Read for the one directory this page is about, never the registry.
        "identity": shell.read_git_identity(entry.get("path"), shell.resolved_repository_paths(registry)),
        # ADDITIVE: every `git status --porcelain` line for this directory at render time, untracked included; null
        # when it is not a git repo. Repository scope only: the Queen board never runs it.
        "dirty": facts_shell.dirty(entry.get("path")),
        "plan": shell.read_plan(entry.get("path")),
        "checkpoints": checkpoints,
        "checkpoint_head": shell.read_latest_checkpoint_head(sources),
        "directives": shell.read_directives(entry.get("path")),
        "assimilated": shell.read_assimilated(entry.get("path")),
        # ADDITIVE (arrival brief): how many times HEAD moved forward since the newest checkpoint, from the git dir's
        # reflog and not a fork. `head_moves` is null when it cannot be told; DOCUMENT_VERSION stays 2.
        "since": {
            "head_moves": headlog.read_head_moves(
                entry.get("path"), arrival.checkpoint_epoch(checkpoints[0]) if checkpoints else None
            )
        },
    }


def _grid(registry: dict, scope: dict, local: bool, moment: int, tracks_out: list | None = None) -> dict:
    """The `grid` block: discover manifests globally, select them scoped, sweep at the scope's breadth.

    THE ORDER OF THE THREE STEPS IS FIXED and each one's breadth is different, which is the whole of
    the hardened spec's B6. Discovery globs EVERY registered repository (a local pass over ~14
    directories, milliseconds) because a manifest declaring rows across four repositories lives under
    exactly one of them. Selection then narrows on what a manifest DECLARES, using the scoped
    repository's `owner/repo`. The sweep's breadth is narrower still -- one registry entry in
    repository scope -- and that is the difference between AC1's 0.69s and its 2.30s.

    THE SLUG COSTS A `git remote get-url`, and only in repository scope. That subprocess is why
    `--local` still calls this function rather than skipping it: `--local` opts down from the NETWORK,
    not from local truth. An opt-down caller still wants the declared topology; what it cannot afford
    is `gh`. (This used to name the fzf preview and `drone status` as those callers. Both were retired
    2026-08-27; `skills/borg-switch`'s `borg link --local --all` is the surviving automated one.)

    `--local` IS CHECKED HERE AND NOWHERE DEEPER, and as of AC3 it is checked TWICE, once per network
    path. shell.sweep is never called on the opted-down path, and neither is shell.start_fetch -- so
    no adapter is discovered, no `since` is resolved, no repositories file is staged and no `gh` is
    spawned. NOT "no subprocess": the paragraph above's `git remote get-url` still forks in
    repository scope, so does the dirty count's one `git --no-optional-locks status --porcelain`
    (facts_shell.dirty), and the pane read's one `tmux list-panes -a` forks in either scope
    (facts_shell.live_panes; it replaced the reap overlay's `tmux list-windows` on the read path in
    derive-dont-store S1). test_grid pins the git argv exactly; the same call without `--local` adds
    `gh api graphql` plus the adapter. An
    opt-down that still paid for one of the two NETWORK paths would be a promise the flag does not
    keep. THE THREE HOT LOOPS THIS USED TO NAME ARE ALL GONE (borg.zsh:266's per-keypress preview, a
    5s `borg watch` redraw, drone.zsh's per-tmux-window loop) -- see `_build_parser`'s `--local`
    comment for the retirements. The promise is now kept for
    `skills/borg-switch`'s `borg link --local --all` and for anyone who types the flag: measured at
    0.85s without it against 0.11s with (borg.zsh's `_borg_link_dispatch` records the same number).

    THE FETCH'S GUARD HAS TO BE ITS OWN, and this is the trap in the shape rather than an aside. The
    fetch must START before the sweep for its round trip to overlap, so it sits ABOVE the sweep's
    `local` ternary and is not covered by it. An implementer who inserts the start at the right line
    without the guard makes `borg link --local` spawn `gh` on every cursor move -- which is the
    hardened spec's B1, re-committed. tests/link_sweep.bats' first case ("borg link --local spawns
    zero gh subprocesses, and the same call without it sweeps") is what notices.

    THE FETCH IS UNCONDITIONAL OTHERWISE, over every ref every SELECTED manifest declares. It cannot
    be narrowed to "refs the sweep missed" without waiting for the sweep, which is the serialization
    the overlap exists to avoid; see grid.selected_refs for the measurement that makes narrowing
    worthless anyway.

    `moment` IS THE DOCUMENT'S ONE EPOCH, threaded down so the sweep mark is cut from the same
    instant as `generated_at` and every relative time. A second clock read here would let a document
    state a `since` that does not correspond to its own `generated_at`.

    KNOWN AND ACCEPTED COST, recorded rather than gated: this function is not mode-gated, so every
    invocation pays one `git remote get-url` in repository scope plus a listdir of each manifest root
    (`.stacks`, `.borg/chains`) per registered repository. THE MULTIPLIER THAT MADE THIS WORTH A PARAGRAPH IS GONE -- it
    used to read "`drone status` pays [this] per tmux window ... measured at 12 windows against a 14-repository
    registry, 12 forks and ~168 listdirs for a table that greps one `Status:` line", and `drone
    status` exits 1 with "unknown command 'status'". Divide by the window count: one fork and ~14
    listdirs, once, per typed command. It is bounded, it is local, and the two obvious "fixes" are
    still both worse for reasons that never depended on the multiplier: mode-gating the grid is what
    B1's rejected alternative was rejected for (two modes of one command answering the same question
    with different data, and `--json` MUST carry the grid for AC3's verification), and per-process
    memoization buys nothing for a process that renders one document and exits.

    `picture_width` IS STAMPED HERE AND NOT IN `grid.build_grid`, WHICH OWNS EVERY OTHER KEY IN THE
    BLOCK. build_grid cannot: `grid.py` is pure Domain and `picture.py` already imports `grid`, so
    `grid` importing `picture` is a hard cycle -- the exact one picture.py exists on the other side
    of. This module is the impure boundary the width-check directive nominates, for the same reason it
    owns BrokenPipeError. The measurement itself is `picture.max_row_width`, pure; only the decision
    to publish it is here.

    NESTED UNDER `grid`, NOT AT THE TOP LEVEL, and that is a wire fact rather than taste:
    `skills/borg-link/SKILL.md` pipes the document through a `jq` whitelist that selects `grid`
    wholesale, so a nested key rides through and a top-level one is silently dropped on the skill's
    own path.

    `DOCUMENT_VERSION` STAYS 2. Purely additive inside an additive block, no pre-existing key narrows
    -- the same terms `scope`, `grid` and AC4's `ready`/`draft` took. Bumping would fire the skill's
    version-skew warning for a document it can still read perfectly. AC4's amendment ("the wire is not
    additive when a renderer is already reading the key it adds") is checked and clears: no renderer
    read `picture_width` before this change, and `_width_line` is silent at and below the budget, so
    no golden moves.

    KNOWN AND ACCEPTED COST, recorded rather than memoized: on the human path the picture is now
    rasterized twice -- once here for the width, once in `render._grid_section` for the rows. Both are
    pure and in-memory over at most a dozen nodes, and the hot loops that would have made it matter
    (the fzf preview, `borg watch`, `drone status`) were retired on 2026-08-27. A cache keyed on the
    manifest list is more moving parts than the cost it removes.
    """
    manifests, warnings = shell.discover_manifests(registry)
    directory = grid.repository_dir(registry, scope)
    slug = shell.repository_slug(directory) if directory else ""
    selected, select_warnings = grid.select_manifests(manifests, scope, slug)
    # STARTED HERE, COLLECTED BELOW, WITH THE BLOCKING FAN-OUT BETWEEN THEM. `selected` is the first
    # line at which the ref set exists and the sweep is the next thing that blocks, so this is the
    # only pair of lines where the overlap is free. The `--local` result carries no warning of its
    # own: the sweep's already says "nothing was fetched", and two lines saying the same thing is
    # noise on the mode fzf re-renders per keypress.
    pending = None if local else shell.start_fetch(grid.selected_refs(selected))
    sweep = (
        grid.no_sweep(["sweep: --local -- states come from what each manifest declares, nothing was fetched"])
        if local
        else shell.sweep(grid.scoped_repositories(registry, scope), now=moment)
    )
    fetch = grid.no_fetch() if pending is None else shell.finish_fetch(pending)
    # HANDED BACK, NOT RE-FETCHED: the WAITING ON YOU rows are built from this very sweep (see `_waiting`).
    if tracks_out is not None:
        tracks_out.extend(sweep.get("tracks") or [])
    block = grid.build_grid(scope, slug, sweep, fetch, selected, warnings + select_warnings)
    block["picture_width"] = picture.max_row_width(block["manifests"])
    # STAMPED HERE, LIKE `picture_width` DIRECTLY ABOVE, and for the same reason: `build_grid` is
    # handed the SELECTED manifests, and a refused file is by definition not among them -- the only
    # surviving trace is its warning. `directory` is the repository this invocation resolved to, and
    # narrowing by it is what stops a broken manifest in some other registered repository changing
    # what this page says about itself. Empty in orchestrator scope, where the ladder's first arm
    # answers before this is read.
    block["refused"] = len(shell.refused_manifest_paths(warnings, directory))
    # THE SAME STAMP, FOR THE SAME REASON, for a repository whose manifests sit under a retired root: they are
    # not read, so they are not among `manifests` either, and an empty STACKS section would be the confident
    # falsehood "no stack declares work here". Counted per repository (a repository holding both retired roots
    # warns twice), additive inside the `grid` block, so no pre-existing key moves.
    block["unmigrated"] = len(set(shell.unmigrated_repositories(warnings, directory)))
    return block


def _waiting(repositories: dict, scope: dict, local: bool, tracks: list[dict], compass: dict | None = None) -> dict:
    """The `waiting` key: the chooser's YOU rows, built by `borg next`'s own functions over THIS page's sweep.

    ONE ROUTER FOR "WHAT IS MINE" (decided by Noah 2026-10-09): `nextpick_cli.item_rows` is the call the chooser
    makes, so the rows, their order and the hidden counts match `borg next` exactly. The sweep is the one `_grid`
    already ran, passed in, so there is no second `gh` round trip; `--local` has no sweep and so no PR rows, the
    same as `borg next --local`. NEVER writes next-recs.jsonl: only the row-building half of nextpick runs.
    `compass` is the block this page renders, handed to the ranking so the compass orders these rows exactly as it
    orders `borg next`'s.
    In repository scope only that repository's rows are built, because the sweep covered only that repository; the
    Queen's checkpoint rows (label `queen`) join every other scope and never a repository page.
    `next` is the first row of the same uncapped work, before the cap (`{project, next_step, detail, owner}` or
    null): the page keeps only YOU rows, so the first AGENT or unowned item would otherwise not be in the document
    and NEXT would say "nothing is ready" above a checkpoint that holds one. Additive; same call, no second sweep.
    `next_items` is every such non-YOU row whole (`nextpick.core.upcoming`), for the repository page's Next list, and
    `[]` on any other scope. Additive.
    Fail-open: any failure degrades to an empty block that says why.
    """
    try:
        repo = str(scope.get("repository") or "")
        scoped: dict = (
            {repo: repositories[repo]} if scope.get("kind") == "repository" and repo in repositories else repositories
        )
        by_repository = recon_core.merge_by_repository(tracks)
        rows, degraded, hidden, first, upcoming = nextpick_cli.item_rows_with_next(
            scoped, local, swept=(by_repository, None), compass=compass, queen=scope.get("kind") != "repository"
        )
    # JUSTIFICATION: a side block must never take the page down; degrade and say why.
    except Exception as exc:  # pylint: disable=broad-exception-caught
        rows, degraded, hidden, first, upcoming = (
            [],
            f"waiting rows failed: {exc}",
            dict(nextpick_core.NO_HIDDEN),
            None,
            [],
        )
    return {
        "rows": [row for row in rows if row.get("owner") == "YOU"],
        "hidden": hidden,
        "hidden_lines": nextpick_core.hidden_lines(hidden),
        "degraded": degraded,
        "next": first,
        # The repository page's Next list, whole; the Queen's page lists no such rows, so its document carries none.
        "next_items": upcoming if scope.get("kind") == "repository" else [],
    }


# JUSTIFICATION: six independent inputs of one assembly step; a container would only relocate the names.
# pylint: disable-next=too-many-arguments,too-many-positional-arguments
def _grid_and_waiting(
    overlaid: dict, repositories: dict, scope: dict, local: bool, moment: int, mode: str, compass: dict | None = None
) -> tuple[dict, dict | None]:
    """The `grid` block and the `waiting` block, the second built from the sweep the first performed."""
    tracks: list[dict] = []
    block = _grid(overlaid, scope, local, moment, tracks)
    return block, (None if mode == "porcelain" else _waiting(repositories, scope, local, tracks, compass))


def _record_glance(doc: dict, local: bool) -> None:
    """Cache the glance line `borg next --line` reads. `borg link` is its ONLY writer: it alone sees the chooser rows
    AND the manifest decisions, so the line is derived from the page's own items (`render.glance_line`). Fail-open."""
    try:
        line = render.glance_line(doc, local)
        # The document's own epoch (`generated_at`), not a second clock read: `_document` reads the clock exactly once.
        moment = core.iso_to_epoch(doc.get("generated_at"))
        if line is not None and moment is not None:
            nextpick_shell.write_glance(line, moment)
    # JUSTIFICATION: a side-channel cache must never fail the page it is derived from.
    except Exception:  # pylint: disable=broad-exception-caught
        pass


def _aggregates(wanted: bool) -> tuple[list[dict], list[dict]]:
    """The two per-registry aggregate collectors, or two empty lists when nothing will read them.

    THE REGISTRY IS READ A SECOND TIME HERE, BARE, and that is deliberate rather than a missed
    dedup: borg.zsh:163 feeds these two collectors `borg_registry_read` (the RAW registry), not the
    state-overlaid one `_document` already holds. Collapsing the two reads changes which snapshot
    the aggregates describe. Kept as its own function so `raw` cannot leak into `_document`, whose
    locals are otherwise at pylint's ceiling.
    """
    if not wanted:
        return [], []
    raw = shell.read_registry()
    return shell.collect_all_directives(raw), shell.collect_all_assimilated(raw)


# JUSTIFICATION: the assembly step of one document; every local is a distinct input to core.assemble.
def _document(  # pylint: disable=too-many-locals
    repository: str, show_all: bool, mode: str, local: bool = False, overview: bool = False
) -> dict:
    """Assemble the `borg link` document for one invocation, consumed by `--json`, `--porcelain` and
    the one human renderer.

    BREADTH IS APPLIED HERE AND NARROWED IN THE RENDERER, WHICH IS WHY `DOCUMENT_VERSION` STAYS 2.
    core.assemble's docstring prices a version bump at the moment a PRE-EXISTING key narrows; under
    AC2 none does. The `--json` wire is byte-compatible with v2 from any cwd (see `need_aggregate`
    below), and what "scope" changes is which SECTIONS render.document prints (since 2026-10-13 it picks
    the Queen's section list or one directory's by scope.kind), not what the document carries.

    Skipping unread work is still done here, but ITS ORIGINAL JUSTIFICATION HAS LAPSED AND NOTHING
    REPLACES IT. This paragraph used to read "`_document` is READ-ONLY but re-executed per call site:
    drone.zsh:964 calls it once per tmux window inside cmd_status's loop, and borg.zsh's fzf preview
    re-executes it synchronously on every cursor move." Neither call site exists: `grep -n 'borg link'
    drone.zsh` returns exactly one hit, `drone link`'s single `exec` pass-through, and
    `grep -c -- '--preview' borg.zsh` is 0. There is no hot loop left in the tree, so the skip now
    saves a 14-repository `directives`/`assimilated` glob once per typed command. It is kept because it
    is already written and costs nothing, NOT because a measured caller needs it -- do not cite it as
    a latency protection without re-measuring first.

    THE S1 CORRECTION THAT USED TO SIT HERE IS RETIRED WITH ITS SUBJECT. It said an earlier docstring
    wrongly claimed the fzf preview ran `--porcelain`, and that the real preview
    (`--preview "borg link --local {1}"`) re-executed the HUMAN mode per keypress, so mode gating
    protected nothing. The preview was retired 2026-08-27 and cli_contract.bats' B15 pins its absence
    by grep. What survives is only `cmd_switch`'s own `cmd_ls --porcelain | fzf` pipe, which builds
    `borg switch`'s picker input list exactly once. THE TRANSFERABLE RULE OUTLIVES THE PREVIEW: never assume a mode
    is cold because it looks expensive to invoke -- if network or sweep cost is put behind a mode,
    measure the call sites, do not reason about them.

    THE GRID IS DELIBERATELY NOT MODE-GATED (S3), unlike everything above. Skipping unread work is
    the rule for `directives`/`assimilated`/`focus` because those are display sections a given
    renderer either prints or does not. The grid is not a section, it is the DERIVED FACT the front
    door exists to serve, and gating it by mode would reconstitute exactly what B1's rejected
    alternative was rejected for: two modes of one command answering the same question with different
    data. `--json` in particular must always carry it -- AC3's verification is an assertion over
    `.grid.manifests[].nodes[].state` with no renderer involved. The cost of carrying it on a mode
    that does not print it is bounded and known: a local directory glob, plus one `git remote get-url`
    in repository scope, plus a sweep that `--local` removes at every hot call site.

    FIVE further judgment calls, unchanged from before this function became mode-aware: (i)
    `shell.now_epoch()` is called EXACTLY ONCE and threaded into facts_shell.registry, format_iso,
    visible_repositories, public_entry and cortex_pending -- a second clock read would let a countdown
    and a relative time in one document describe different instants; (ii) facts_shell.registry() is
    called exactly ONCE (it forks tmux and reads every repository's state, reflog and checkpoints; two
    calls give two snapshots and make the table, the order and the active count disagree -- the bug
    shell.py's registry_with_state docstring says the port fixed); (iii) `core.active_count` runs on the
    UNFILTERED overlaid registry, matching _borg_active_count (borg.zsh:115), which never applied the
    archived filter; (iv) when the aggregate collectors run, registry.json is read a SECOND time --
    bare, inside `_aggregates`, alongside the state-overlaid `overlaid` here -- on purpose, because
    borg.zsh:163 feeds them borg_registry_read (the RAW registry), not the state-overlaid one; do not
    collapse it into one read; (v) `total_projects` is `len(overlaid.get("repositories"))`, from the UNFILTERED
    overlaid map -- NOT from `repositories` (the --all-filtered map) or `order`.
    """
    # `--overview` IS THE QUEEN VIEW FROM ANYWHERE, so it also drops a positional: a request for the whole
    # collective and for one repository cannot both be answered, and the flag is the more specific ask.
    repository = "" if overview else repository
    moment = shell.now_epoch()
    overlaid = overlay.with_checkpoint_summaries(facts_shell.registry(now=moment))
    repositories = core.visible_repositories(overlaid, show_all, moment)
    order = core.order_repositories(repositories)

    # Scope is computed from the UNFILTERED overlaid registry, not `repositories`: --all is a display
    # filter, and an archived repository is still the repository you are standing in. Resolving
    # scope against the filtered map would make `borg link` inside an archived repository silently
    # report orchestrator breadth.
    scope = core.scope_for(
        shell.cwd(),
        shell.orchestrator_root(),
        shell.resolved_repository_paths(overlaid),
        local=local,
        requested_repository=repository,
        overview=overview,
    )

    # `bool(repository) or ...` AND NOT A PURELY SCOPE-DERIVED TEST. scope_for honours a positional only
    # when it is IN THE REGISTRY; an unregistered name deliberately falls through to cwd resolution
    # and yields kind="orchestrator". Gating focus on scope alone therefore DELETES the
    # RepositoryNotFound path for `borg link ghost` from any cwd outside a registered repository -- exit
    # 0 with a full board instead of exit 1. cli_contract.bats' "link <repository> dies non-zero on a
    # repository that is not registered" and test_cli.py's three RepositoryNotFound cases are the evidence,
    # and they are untouched by AC2 on purpose.
    need_focus = mode != "porcelain" and (bool(repository) or scope["kind"] == "repository")
    # COMPUTED ABOVE THE AGGREGATE BLOCK, and the hoist is load-bearing rather than tidy. `_focus`
    # raises RepositoryNotFound before anything else runs, which is what keeps a tmux window name that
    # is not a registry key as cheap as it is today (drone.zsh:964 calls this once per window). Below
    # the aggregates, that same miss would first pay a 14-repository directives-and-assimilated glob.
    #
    # `repository or scope["repository"]` IS THE FIX FOR THE MODAL HUMAN INVOCATION. `_focus`
    # short-circuits on an empty positional, so passing `repository` alone would make `cd <repo> &&
    # borg link` -- no argument at all -- render the IN FOCUS placeholder, no `Status:` line, and
    # empty QUEUED/SHIPPED for a repository with directives on disk. The golden harness renders
    # repository context BOTH ways against the SAME golden so no future edit can un-fix it.
    focus = _focus(repository or scope.get("repository") or "", overlaid, moment) if need_focus else None

    # `--json` IS SCOPE-INDEPENDENT, and that is the actual precondition for not bumping
    # DOCUMENT_VERSION. skills/borg-link/SKILL.md runs a bare `borg link --json | jq '.directives |=
    # (...)'`, and only borg-collective carries a `.borg-project` marker, so that call routes from
    # INSIDE whatever repository the session is in. Scope-gating the aggregates would report
    # "Queued: 0 directives" for the whole collective at `.version == 2` -- which references/fallback.md maps to
    # "CLI path. Never fall back." A wrong answer, not a missing one. Neither hot loop is `--json`.
    #
    # THE HINT PAGE READS NOTHING (2026-10-13). A cwd that is neither the Queen root nor inside a registered
    # path renders a short page that names no repository, so in the human mode the aggregates, the cortex
    # file, the sweep and the waiting rows would all be fetched to be thrown away. `--json` and `--porcelain`
    # are not skipped: they are machine surfaces and carry the whole document from any cwd, as always.
    hint_only = mode == "human" and bool(scope.get("unregistered"))
    need_aggregate = mode == "json" or (mode != "porcelain" and scope["kind"] == "orchestrator" and not hint_only)

    directives, assimilated = _aggregates(need_aggregate)
    # NOT gated with the aggregates any more: the cortex pause row hangs off a BOARD row, and the
    # board renders in both contexts. It is a single ~40-line file read (shell.cortex_pending), not a
    # per-repository glob, so it is priced with the render rather than with the aggregates.
    cortex_pending = [] if mode == "porcelain" or hint_only else shell.cortex_pending(now=moment)

    # THE COMPASS IS READ ONCE, BEFORE THE WAITING ROWS, because the same block orders them (as it orders `borg
    # next`) and the page renders it. Not on `--porcelain` (byte-identical to before) and not on the hint page
    # (which reads nothing). `moment` is the document's one epoch and the reader forks nothing, so `--local`'s
    # subprocess contract is unchanged. Repository names come from the document already in hand.
    compass = (
        None
        if mode == "porcelain" or hint_only
        else compass_shell.read_compass(moment, list(repositories), parents=worktree.repository_parents(repositories))
    )
    block, waiting = (
        (None, None) if hint_only else _grid_and_waiting(overlaid, repositories, scope, local, moment, mode, compass)
    )
    document = core.assemble(
        generated_at=core.format_iso(moment),
        show_all=show_all,
        total_projects=len(overlaid.get("repositories") or {}),
        capacity=core.capacity(core.active_count(overlaid), shell.max_active()),
        projects=repositories,
        order=order,
        directives=directives,
        assimilated=assimilated,
        cortex_pending=cortex_pending,
        focus=focus,
        scope=scope,
        grid=block,
        waiting=waiting,
    )
    # THE COMPASS RIDES THE `--json` WIRE AND THE HUMAN PAGE, in every scope, ADDITIVELY (DOCUMENT_VERSION stays 2):
    # `--porcelain` is byte-identical to before, and the hint page carries none. It is stamped here rather than
    # inside `core.assemble` because that module sits at pylint's 1000-line ceiling and the map is an impure read.
    if compass is not None:
        document["compass"] = compass
    if mode != "porcelain" and not hint_only:
        document["recall_retros"] = retro.summary()
    return document


def _emit(text: str) -> int:
    """Print one already-complete string, and survive a consumer that stopped reading.

    SIGPIPE IS CAUGHT HERE AND NEVER IN render.py, WHICH STAYS PURE. The seven-section document is
    substantially larger than the deep dive it replaces and can exceed the 64KB pipe buffer, so
    `borg link | grep -m1 Status:` -- grep exits on its first match -- can leave this `print` writing
    into a closed pipe. Uncaught, CPython prints a BrokenPipeError traceback, and drone.zsh's status
    table would merge it into a column. Redirecting the remaining stdout at devnull is the documented
    idiom (Python's own `signal` HOWTO): closing or leaving it alone makes the interpreter emit
    "Exception ignored in: <_io.TextIOWrapper ...>" at shutdown instead, which is the same leak by a
    different route.
    """
    try:
        print(text, end="")
        # JUSTIFICATION: this process's own standard stream, not a caller-supplied collaborator.
        sys.stdout.flush()  # pylint: disable=clean-arch-demeter
    except BrokenPipeError:
        # JUSTIFICATION: same stream, and this line is the documented CPython idiom verbatim.
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())  # pylint: disable=clean-arch-demeter
    return 0


def _page(text: str, color: bool) -> str:
    """The human page as it is printed: unchanged, or with every SGR and OSC-8 sequence stripped.

    THE ONE SWITCH for the page (`picture.plain` is the transform). Both human arms route their finished
    string through it, so no call site inside the renderer has to know about colour.
    """
    return text if color else picture.plain(text)


# pylint: disable-next=too-many-arguments,too-many-positional-arguments
def _run(
    repository: str,
    show_all: bool,
    mode: str,
    local: bool = False,
    overview: bool = False,
    color: bool = True,
    full: bool = False,
    stacks: bool = False,
    merged: bool = False,
) -> int:
    """Dispatch one `borg link` invocation; returns the process exit code.

    Mode precedence, strictly: json > porcelain > human. Renders to a SINGLE string and prints it
    ONCE -- never streams a renderer's output incrementally, so a mid-render exception yields zero
    bytes on stdout, never a half-frame. (The reason given here used to be "every consumer swallows
    failure: cmd_watch's `|| true`, drone status's `|| true`, fzf's preview pane"; all three were
    retired -- see shell.py's header. The all-or-nothing write stands on its own: a half-written page
    read as a whole one is a wrong document, and `cli.main`'s `_die_*` can only promise a clean stderr
    failure if stdout is still empty when the exception reaches it.)

    ONE HUMAN ARM, ONE RENDERER CALL. `render.document` is named exactly once in this function, and
    test_render.py asserts that on the source text: a second call site is how "one front door" decays
    back into two modes of one command answering the same question with different data.
    """
    doc = _document(repository, show_all, mode, local, overview)
    _record_glance(doc, local)
    if mode == "json":
        return _emit(jsonlib.dumps(doc) + "\n")
    if mode == "porcelain":
        return _emit(render.porcelain(doc))
    # `--stacks` picks the stacks page; `--merged` (never `--all`, which is archived repositories) draws merged stacks.
    return _emit(_page(render.document(doc, full, stacks, merged), color))


def _render_document_from_stdin(stream, color: bool = True) -> int:
    """Render an ALREADY-BUILT document, read as JSON from `stream`, through the one human renderer.

    THIS IS NOT A FOURTH MODE, AND `_mode` DELIBERATELY DOES NOT KNOW ABOUT IT. The three modes each
    BUILD a document and then choose a serializer; this entry point builds nothing. It exists so one
    invocation of `borg link` can have exactly one document and two consumers, which is the whole of
    the 2026-08-27 `--brief` fold: `_borg_print_briefing` (borg.zsh) captures `--json` once, projects
    it into the narrative prompt, and pipes THAT SAME BYTES back through here when the narrative is
    unavailable. Re-invoking the human arm instead would re-read the clock, re-sweep GitHub and
    re-glob every manifest, so the page the user finally reads could disagree with the prompt it fell
    back from -- two truth levels inside one invocation, which is the exact defect the fold removes.

    A SEPARATE FUNCTION, NOT A SECOND BRANCH IN `_run`, and the separation is pinned rather than
    stylistic: test_render.py asserts `inspect.getsource(cli._run).count("render.document(") == 1`,
    because a second call site inside the dispatcher is how "one front door" decays back into two
    modes of one command. The same reasoning is why this lives here and not in render.py --
    test_render.py also asserts render's public callables are exactly {document, porcelain}, so the
    seam belongs to the artifact that implements the command, not to the pure renderer. Same altitude
    as borg_core/recon/cli.py::main's retirement gate.

    Failures are NOT caught here. A truncated or non-JSON stdin raises, `main`'s single exception
    boundary formats it with `_die_human`, and the caller sees `▸ ERROR:` on stderr with zero bytes
    on stdout -- which is what every other malformed-input path in this module already does.
    """
    return _emit(_page(render.document(jsonlib.load(stream)), color))


def _build_parser() -> argparse.ArgumentParser:
    """Build the stdlib argparse parser: THREE modes (`json`, `porcelain`, `human`) plus four flags
    that are not modes.

    It used to say "all four modes", directly above `--deep`, whose own comment three lines down and
    the module docstring at the top of this file both insist it is NOT one -- and `_mode` reads
    exactly two flags. `--render-document` landing next to it made the miscount a live trap: a reader
    counting flags would make it five. The mode count is `_mode`'s return set and nothing else.
    """
    parser = argparse.ArgumentParser(prog="borg link", description="Emit the borg link document.")
    parser.add_argument("repository", nargs="?", default="")
    parser.add_argument("--json", dest="json_only", action="store_true")
    parser.add_argument("--porcelain", dest="porcelain", action="store_true")
    # PARSED AND IGNORED SINCE AC2, AND IT MUST STAY THAT WAY. `--deep` collapsed into repository
    # scope -- scope_for already resolves `borg link <repository>` to {kind: repository}, so the one
    # document says everything the deep dive said, and keeping it as a MODE would be a third context
    # rendering the same data, which is exactly what "the contexts differ in breadth only" forbids.
    # It stays in the parser because ONE LIVE COPY OF THE DISPATCHER PASSES IT, and it is the worst
    # one to break: borg.zsh's `_borg_link_dispatch` positional arm -- find it with
    # `grep -n -- '_link_py_args=(--deep)' borg.zsh`, which returns exactly one line, the assignment
    # itself. SCOPE THE GREP TO THAT FILE. Run tree-wide the same pattern returns seven hits, because
    # the anchor conversion described below put the literal into six PROSE sites (this comment, its
    # twin in test_cli.py, two lines of borg_core/link/CLAUDE.md, and two directives under docs/plans/directives/);
    # a reader who greps the tree and counts is reading commentary, not callers. That arm serves
    # every `borg link <repository>` a human types and every `drone link`, so deleting the argument
    # makes argparse exit 2 on the most-typed invocation of the command.
    #
    # ANCHORED BY THE CODE, NOT BY A LINE NUMBER (2026-08-28). This comment, its twin in
    # test_cli.py's `test_deep_is_accepted_and_ignored`, and two lines of borg_core/link/CLAUDE.md all read
    # `borg.zsh:3111`, a number that matched NEITHER main NOR the branch that last edited them -- and
    # any insertion above the arm invalidates it again with nothing failing. `grep` for the assignment
    # instead. The same edit dropped this comment's "which IS the fzf preview's path, re-executed on
    # every cursor move": `cmd_switch`'s `fzf` call has no `--preview` flag at all, so that hot loop
    # is not a weaker justification, it is a nonexistent one. The surviving justification is stronger
    # anyway -- a human's own `borg link <repository>` exiting 2.
    #
    # THE COUNT WAS CORRECTED IN AC2/S4. It used to say THREE copies, naming bin/link-parity-harness
    # and the byte-copy at ~/.claude/bin/link-parity-harness alongside borg.zsh. Neither ever passed
    # `--deep`: the harness looped a bare POSITIONAL (`modes.extend(("deep:" + p, [p]) ...)`), and
    # `git log -S -- bin/link-parity-harness` finds the flag in no revision of that file. The two
    # phantom copies were wrong from the commit that wrote them; S4 then retired the harness's render
    # leg, so they are now gone twice over. The justification does not weaken by losing them -- one
    # copy on the path that swallows the failure silently was always the entire argument.
    parser.add_argument("--deep", dest="deep", action="store_true")
    parser.add_argument("--all", dest="show_all", action="store_true")
    # AC1's ONLY opt-down, and as of S3 it is no longer inert. It makes `_grid` call grid.no_sweep()
    # instead of shell.sweep(), so no adapter is discovered, no `since` is resolved and NO SUBPROCESS
    # of any kind is spawned -- the grid still renders, from what each manifest declares. It is the
    # ONE AUTOMATED CALLER LEFT, DOWN FROM FIVE, and the flag survives on it plus the typed case.
    # This used to call `--local` "the sole protection for every hot loop in the tree" and name five:
    # borg.zsh:266's per-keypress fzf preview, borg.zsh:2225's 5s watch redraw, drone.zsh:964's
    # per-tmux-window loop, skills/borg-switch's widest-breadth `--all` call, and
    # bin/link-parity-harness's 34 invocations. Four are gone -- `grep -c -- '--preview' borg.zsh` is
    # 0, `watch` has no arm in the case dispatch, `grep -n 'borg link' drone.zsh` returns only `drone
    # link`'s `exec`, and AC2/S4 retired the harness's render leg (the surviving `primitives` leg
    # spawns no `borg` subcommand at all). THE SURVIVOR IS skills/borg-switch's `borg link --local
    # --all`, where `--local` is mandatory and documented as such in that SKILL.md: `--all` is the
    # widest breadth there is, and the picker only wants names off the registry. There is no hot loop
    # behind the flag any more, so justify future work on the measured 0.85s/0.11s delta, not on a
    # per-keypress redraw that no longer exists.
    #
    # THIS COMMENT USED TO SAY "changes no behavior yet". It was true in S1 and false the moment the
    # sweep landed, and leaving it would have repeated the exact defect the hardened spec's B1 is:
    # a stale comment about `borg link`'s cost, cited downstream as proof of a protection that was
    # not there. Anyone reading this as dead plumbing and deleting a `--local` from a call site is
    # removing a network sweep's only brake.
    parser.add_argument("--local", dest="local", action="store_true")
    # FORCES THE QUEEN VIEW FROM ANYWHERE (2026-10-13). Run outside the Queen root, `borg link` is a page about
    # that one directory; the cross-repository overview is the Queen's page, and this is how a caller standing
    # in a worktree asks for it anyway. Its one automated caller is skills/borg-switch (`borg link --local
    # --all --overview`), which wants every repository's name from whatever cwd the session is in. It sets
    # scope.kind to orchestrator and ignores a positional; no JSON key is added or narrowed.
    parser.add_argument("--overview", dest="overview", action="store_true")
    # THE QUEEN'S PAGE WITH NO BUDGET (doorways S2). The compact page holds STACKS and QUEUED to a count and one
    # command, and that command is `borg link --overview --full`: every stack drawn, every directive listed, every
    # signal and waiting row. Presentation only -- `--json` carries the same document with or without it, and the
    # directory's page has no budgeted section, so it means nothing there. `--all` was checked first and is not
    # this: it only un-hides archived repositories on the board.
    parser.add_argument("--full", dest="full", action="store_true")
    # EVERY OPEN STACK, DRAWN (#534): the command the pages' STACKS lines point at, and the one `/borg-link` runs for
    # a graph, dependency or chain question. `[repository]` narrows it to the stacks that include that repository.
    parser.add_argument("--stacks", dest="stacks", action="store_true")
    # MERGED STACKS (#562): `--stacks --merged` draws them too. It implies `--stacks`; alone it would do nothing.
    parser.add_argument("--merged", dest="merged", action="store_true")
    # NOT A MODE. Reads a document off stdin and renders it; builds nothing, sweeps nothing, reads no
    # clock. Its one caller is `_borg_print_briefing`'s fallback (borg.zsh), and `_render_document_from_stdin`
    # carries the reasoning. It is gated in `main()` ABOVE `_run` rather than inside `_mode` so the
    # three-mode invariant this file opens with stays literally true.
    parser.add_argument("--render-document", dest="render_document", action="store_true")
    return parser


def _mode(args: argparse.Namespace) -> str:
    """THREE MODES, not four: `json`, `porcelain`, `human`. `args.deep` is deliberately not read --
    see `_build_parser` for why the flag still exists."""
    if args.json_only:
        return "json"
    if args.porcelain:
        return "porcelain"
    return "human"


def main(argv: list[str] | None = None) -> None:
    """Entrypoint for `python3 -m borg_core.link.cli`.

    A SINGLE exception boundary, formatter chosen by mode: `_die_json` for `--json` (no ANSI, the
    `borg link: {message}` shape a machine consumer can rely on), `_die_human` for the three human
    modes. Both die formatters print to stderr and exit 1 with zero bytes on stdout -- A3 depends on
    `--json` never leaking a traceback onto stdout, so the catch here must be as broad as the human
    path's always was. A syntactically-valid registry with a non-dict repository entry (e.g.
    `{"projects":{"foo":null}}`, a plausible partial-write artifact) raises AttributeError from
    core.py's `entry.items()`/`entry.get()` -- not ValueError, not OSError, and NOT RepositoryNotFound.
    borg_core/registry/shell.py already wraps JSONDecodeError in ValueError, so corrupt JSON was
    never the uncovered case; a narrow `except (ValueError, OSError)` on the `--json` path left every
    entry-shape violation (null entry, list entry, string entry, non-dict `projects`, non-dict
    registry root) to fall through as an UNCAUGHT TRACEBACK -- stderr, exit 1, and no document.

    THAT CLAUSE USED TO NAME THE WRONG STREAM -- it said the traceback landed on the OUT stream,
    "verified live before this fix" -- and it could only ever have been wrong: Python writes an
    uncaught traceback to STDERR, always, so no live run could have produced what it claimed. Filed
    as F2 of `docs/plans/directives/2026-08-16-link-port-latent-defects.md`, corrected here. The
    justification for the broad `except` does not depend on it and is untouched: what a `--json`
    consumer gets from an uncaught AttributeError is an EMPTY out stream and a non-zero exit carrying
    no machine-readable reason, and `_die_json` exists to make that a parseable failure instead.

    This is the ONLY exception boundary in this module, placed here because `_run`/`main` is the
    only point that already knows the mode.
    """
    parser = _build_parser()
    args = parser.parse_args(argv)
    # REJECTED AT THE PARSER, not reconciled downstream. `--render-document` is not a mode: it prints
    # the human page from stdin whatever `--json`/`--porcelain` say. Combined with one of them, `mode`
    # was still computed first, so `--json --render-document` selected the JSON die formatter and then
    # emitted the human ANSI page -- a request answered by ignoring half of it. Making `die` follow
    # the output instead would have kept the combination "working" while still ignoring the flag the
    # caller passed; refusing is the only answer that does not silently discard user intent, and the
    # one live caller (borg.zsh's `_borg_print_briefing` fallback) passes `--render-document` alone,
    # so nothing on any shipped path reaches this. Not a mutually-exclusive argparse group: that would
    # also forbid `--json --porcelain`, which is a LIVE combination resolved by `_mode`'s documented
    # precedence.
    if args.render_document and (args.json_only or args.porcelain):
        parser.error("--render-document is not a mode; it cannot be combined with --json or --porcelain")
    # `--stacks` with no repository is the whole registry from any directory, like `--overview`.
    args.stacks = args.stacks or args.merged
    args.overview = args.overview or (args.stacks and not args.repository)
    mode = _mode(args)
    color = _color_enabled(os.environ)
    die = _die_json if mode == "json" else functools.partial(_die_human, color=color)
    try:
        if args.render_document:
            exit_code = _render_document_from_stdin(sys.stdin, color)
        else:
            exit_code = _run(
                args.repository,
                args.show_all,
                mode,
                args.local,
                args.overview,
                color,
                args.full,
                args.stacks,
                args.merged,
            )
    except RepositoryNotFound as exc:
        die(_not_found_message(exc))
    # JUSTIFICATION: entry-shape violations raise AttributeError, not ValueError/OSError; must die clean.
    except Exception as exc:  # pylint: disable=broad-except
        die(str(exc))
    raise SystemExit(exit_code)


def _not_found_message(exc: RepositoryNotFound) -> str:
    return f"repository '{exc.repository}' not in registry. Run: borg add [path]"


if __name__ == "__main__":
    main()
