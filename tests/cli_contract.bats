#!/usr/bin/env bats
# CLI CONTRACT SUITE — the only tests that execute borg.zsh under a real zsh.
#
# WHY THIS FILE EXISTS. Every other suite in tests/ sources or invokes code from bats, which runs
# under BASH. borg.zsh is ZSH. On 2026-08-11 two bugs were found that had been live since #95
# precisely because nothing ever ran the CLI in its own interpreter:
#
#   1. `${BASH_SOURCE[0]:-$0}` — BASH_SOURCE is a bash-only array that expands to EMPTY in zsh, and
#      zsh's $0 inside a sourced file has no directory component, so `dirname` returned "." and the
#      repo's shipped recon adapters fell out of the search path entirely.
#   2. `IFS=:; set -- $var` — zsh does NOT word-split unquoted parameter expansions, so this yielded
#      ONE positional parameter under zsh and TWO under bash. Adapter discovery iterated zero dirs.
#
# Both are invisible to a bash harness by construction. `borg recon` reported "No recon adapters
# found" and exited 0 while the bats suite stayed green.
#
# WHAT THIS SUITE IS. Black-box. It shells out to the real script and asserts on observable exit
# codes and output. It will NOT localize a fault to a function — that is the unit suites' job. Its
# value is that it runs the real interpreter on the real userland.
#
# INVARIANT: every test here must invoke the CLI via `zsh` explicitly. Do not "simplify" these to
# direct invocation — the shebang would still be honored, but making zsh explicit is the point of
# the file and is asserted by the meta-test at the bottom.

load test_helper/setup

BORG="${BATS_TEST_DIRNAME}/../borg.zsh"

setup() {
    setup_temp_dirs
    # setup_temp_dirs sandboxes HOME/XDG_CONFIG_HOME/BORG_DIR/BORG_REGISTRY but NOT XDG_DATA_HOME.
    # Discovered during this file's own integration pass: on a developer machine that exports
    # XDG_DATA_HOME in its shell profile (common — e.g. `~/.local/share`), an unsandboxed vinculum
    # or doctor test silently reads (and for vinculum pub/sub, would WRITE to) the real
    # $XDG_DATA_HOME/borg/vinculum or $XDG_DATA_HOME/borg/*.log files instead of a fixture — a real
    # CRITICAL SAFETY RULE #2/#3 violation that a bare `HOME` override does not catch. Matches the
    # existing per-file convention already used in tests/doctor.bats, tests/vinculum.bats, and
    # tests/vinculum-watch.bats (each exports XDG_DATA_HOME locally rather than it living in the
    # shared setup_temp_dirs helper), so this follows established precedent rather than introducing
    # a new one.
    export XDG_DATA_HOME="${BATS_TEST_TMPDIR}/data"

    # STAND AT THE QUEEN ROOT (2026-10-13). Every `link overview ...` case below is about the Queen's page, and a
    # bare `borg link` is the Queen's page only at the Queen root: a cwd that is neither the root nor inside a
    # registered path prints the hint page (pinned by "an unregistered directory ..."), and the bats cwd is the
    # repository under test. Cases that need a registered directory `cd` into it themselves.
    export BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/queen"
    mkdir -p "$BORG_ORCHESTRATOR_ROOT"
    cd "$BORG_ORCHESTRATOR_ROOT"
}

# Run the CLI under an explicit zsh. Stdout+stderr merged; callers assert on $output/$status.
run_zsh_borg() {
    run zsh "$BORG" "$@"
}

# ── dispatch ─────────────────────────────────────────────────────────────────

@test "contract: help exits 0 and renders under zsh" {
    run_zsh_borg help
    [ "$status" -eq 0 ]
    [[ "$output" == *"THE BORG COLLECTIVE"* ]] || false
}

# The /borg-link skill is `borg link`, and outside the Queen's root `borg link` is ONE directory's page: the
# overview exists only at the Queen's root or with --overview. The help line used to say "overview or deep
# dive", which described the two pages `borg link` printed before scope picked between them.
@test "contract: borg help describes /borg-link as this directory's page, not 'overview or deep dive'" {
    run_zsh_borg help
    [ "$status" -eq 0 ]
    [[ "$output" == *"/borg-link"*"this directory's page"* ]] || false
    [[ "$output" != *"overview or deep dive"* ]] || false
}

@test "contract: unknown command exits non-zero with a pointer to help" {
    run_zsh_borg definitely-not-a-command
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown command"* ]] || false
}

@test "contract: version exits 0 and prints a bare version string" {
    run_zsh_borg version
    [ "$status" -eq 0 ]
    [[ "$output" == *.*.* ]] || false
}

# ── guards the alias removal (2026-08-11) ────────────────────────────────────
# These aliases were removed because six names for one command meant the docs, the skills, and the
# research all disagreed about what to call it. Removal must (a) actually take effect and (b) point
# somewhere useful — a bare "unknown command" would send years of muscle memory into a dead end.
# The unit-level version of this test previously passed VACUOUSLY: it asserted `borg help` output
# contained "ls", which stayed true after removal because the help text lists the removed names.

@test "contract: removed aliases exit non-zero and name 'borg link'" {
    for alias_name in ls status hail brief; do
        run_zsh_borg "$alias_name"
        [ "$status" -ne 0 ]
        [[ "$output" == *"borg link"* ]] || false
    done
}

# PROBED THROUGH A SHAPE THAT ACTUALLY DISPATCHES. Until 2026-08-26 this ran `borg link --help`,
# which fell into _borg_link_dispatch's lenient `-*)` arm and rendered the whole overview. S4 gave
# `--help` an explicit arm that returns at the TOP of the function, so the same invocation now
# touches no dispatch arm at all. Measured: replacing the entire overview arm with
# `die "overview deleted by mutation"` left this case AND its cli_smoke twin green. `--local`
# because a bare `borg link` sweeps the network post-S3; the seeded registry because the empty
# default short-circuits to "No repositories registered" before any document is built. The `--help`
# WORDING is asserted separately, by the AC1 case further down this file.
@test "contract: link is still dispatched and is not itself reported as removed" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle","summary":"Solo."}}}' \
        > "$BORG_REGISTRY"

    run_zsh_borg link --local
    [ "$status" -eq 0 ]
    [[ "$output" == *"THE BORG COLLECTIVE"* ]] || false
    [[ "$output" == *"solo"* ]] || false
    [[ "$output" != *"unknown command"* ]] || false
    [[ "$output" != *"was removed"* ]] || false
}

# A registry row with `"summary": null` is what `borg add` writes before any debrief. d9e27f6 ran it
# through `str()` at assembly, so the board printed the word None where "(no summary)" belongs.
@test "contract: a null summary prints no placeholder and no None on the board" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle","summary":null}}}' \
        > "$BORG_REGISTRY"

    run_zsh_borg link --local
    [ "$status" -eq 0 ]
    plain="$(printf '%s' "$output" | sed $'s/\x1b\\[[0-9;]*m//g')"
    [[ "$plain" != *"(no summary)"* ]] || false
    [[ "$plain" != *"None"* ]] || false
}

# ── A repository's summary comes from its latest CHECKPOINT, or it has none ──────────────────────────────
#
# Each case registers a `summary` the way summarize.py would have stored it. The registry value is the
# decoy: `borg link` must never display it. The checkpoint FILES are real, written under the repository's
# path, so these cases fail if production reads anything but the file.

@test "contract: a repository whose stored summary is a greeting and which has no checkpoint renders no summary" {
    _link_mock_tmux ""
    local ws="${BATS_TEST_TMPDIR}/ws/greeter"
    mkdir -p "$ws"
    cat > "$BORG_REGISTRY" <<EOF
{"repositories":{"greeter":{"path":"$ws","source":"cli","status":"idle","summary":"What's up buttercup?"}}}
EOF

    run_zsh_borg link --local
    [ "$status" -eq 0 ]
    local plain
    plain=$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')
    [[ "$plain" == *"greeter"* ]] || false
    [[ "$plain" != *"buttercup"* ]] || false
    [[ "$plain" != *"(no summary)"* ]] || false

    run_zsh_borg link greeter --local
    [ "$status" -eq 0 ]
    plain=$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')
    [[ "$plain" != *"buttercup"* ]] || false
    [[ "$plain" != *"Summary"* ]] || false
}

@test "contract: a repository with a checkpoint renders its tl;dr, flattened, without bold markers" {
    _link_mock_tmux ""
    local ws="${BATS_TEST_TMPDIR}/ws/shipper"
    mkdir -p "$ws/.borg/checkpoints"
    printf '**tl;dr** — Shipped the **summary** change;\nnext is the contract step.\n\n## 2. Accomplished\n\n- Not this.\n' \
        > "$ws/.borg/checkpoints/2026-08-02-1000.md"
    printf '**tl;dr** — An older checkpoint.\n' > "$ws/.borg/checkpoints/2026-08-01-1000.md"
    cat > "$BORG_REGISTRY" <<EOF
{"repositories":{"shipper":{"path":"$ws","source":"cli","status":"idle","summary":"What's up buttercup?"}}}
EOF

    run_zsh_borg link shipper --local
    [ "$status" -eq 0 ]
    local plain
    plain=$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')
    local block
    block=$(printf '%s\n' "$plain" | sed -n '/^  Last time:/,/^$/p')
    [[ "$block" == *"Shipped the summary change; next is the contract step."* ]] || false
    [[ "$block" != *"**"* ]] || false
    [[ "$plain" != *"buttercup"* ]] || false
    [[ "$block" != *"An older checkpoint"* ]] || false
}

@test "contract: a checkpoint with no tl;dr falls back to the first Accomplished bullet" {
    _link_mock_tmux ""
    local ws="${BATS_TEST_TMPDIR}/ws/bulleter"
    mkdir -p "$ws/.borg/checkpoints"
    printf '# Checkpoint\n\n## 1. Goal\n\n- Not this one.\n\n## 2. Accomplished\n\n- Landed the reader.\n- Second thing.\n' \
        > "$ws/.borg/checkpoints/2026-08-02-1000.md"
    cat > "$BORG_REGISTRY" <<EOF
{"repositories":{"bulleter":{"path":"$ws","source":"cli","status":"idle","summary":"What's up buttercup?"}}}
EOF

    run_zsh_borg link bulleter --local
    [ "$status" -eq 0 ]
    local plain
    plain=$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')
    local block
    block=$(printf '%s\n' "$plain" | sed -n '/^  Last time:/,/^$/p')
    [[ "$block" == *"Landed the reader."* ]] || false
    [[ "$block" != *"Second thing."* ]] || false
    [[ "$block" != *"Not this one."* ]] || false
    [[ "$plain" != *"buttercup"* ]] || false
}

@test "contract: briefing was removed and points at 'borg link --brief'" {
    run_zsh_borg briefing
    [ "$status" -ne 0 ]
    [[ "$output" == *"borg briefing"* ]] || false
    [[ "$output" == *"borg link --brief"* ]] || false
}

@test "contract: refresh was removed and points at 'borg link --refresh'" {
    run_zsh_borg refresh
    [ "$status" -ne 0 ]
    [[ "$output" == *"borg refresh"* ]] || false
    [[ "$output" == *"borg link --refresh"* ]] || false
}

# ── AC1: `recon` retires as a human-facing verb, engine intact (2026-08-26) ───
# The 2026-08-10 removals above deleted whole commands. This one is narrower and the difference is
# the whole test: the HUMAN digest retires, the MACHINE surface survives, because `borg recon --json`
# and `borg recon --adapters` have a real consumer (skills/borg-link/references/recon.md) that AC1 never asked to break. (merge-tree/gather.py
# and evals/s4-k3 E3 were consumers too until the browser board retired 2026-10-12.)

@test "contract: bare recon exits non-zero and points at 'borg link' (AC1)" {
    run_zsh_borg recon
    [ "$status" -ne 0 ]
    [[ "$output" == *"borg link"* ]] || false
}

@test "contract: a recon modifier alone is not a machine flag (AC1)" {
    # --since/--projects/--sources modify a mode, they do not select one. Without this, moving the
    # gate ahead of the parse loop -- or setting the machine flag from any recognised flag -- reads
    # correctly and leaves the human digest reachable.
    #
    # ALL THREE MODIFIERS, DRIVEN OFF ONE LIST, so the case and its own comment cannot drift apart
    # again. --sources was the one originally left out, and it was not a theoretical gap: adding
    # `_recon_machine=1;` to borg.zsh's `--sources)` arm was measured to leave all 143 cases in this
    # file GREEN while `borg recon --sources github` rendered the full retired human digest
    # ("Recon sweep — since ...", 14 repos, exit 0) on a machine with real adapters.
    local -a probes=(
        "--since 2026-01-01T00:00:00Z"
        "--projects nosuchrepository"
        "--sources github"
    )
    local probe
    for probe in "${probes[@]}"; do
        # Deliberately unquoted: each element is a flag plus its value, two argv words.
        # shellcheck disable=SC2086
        run_zsh_borg recon $probe
        [ "$status" -ne 0 ] || { echo "modifier '$probe' reached the engine" >&2; false; }
        [[ "$output" == *"borg link"* ]] || false
        [[ "$output" == *"was retired"* ]] || false
    done
}

@test "contract: bare module invocation agrees with 'borg recon' (AC2)" {
    # The retirement gate lives in borg_core/recon/cli.py::main() now (S4 originally put it in
    # borg.zsh's dispatch arm). This is the one bats case that reaches the module directly instead
    # of going through the zsh wrapper, so it is the only guard that a fix at the zsh layer alone
    # (leaving `python3 -m borg_core.recon.cli` ungated) would not catch.
    # See docs/plans/assimilated/2026-08-26-recon-retirement-gate-altitude.md.
    run_zsh_borg recon
    local zsh_status="$status"
    local zsh_output="$output"
    [ "$zsh_status" -ne 0 ]
    [[ "$zsh_output" == *"borg link"* ]] || false

    run bash -c "PYTHONPATH='${BATS_TEST_DIRNAME}/..' python3 -m borg_core.recon.cli"
    [ "$status" -ne 0 ]
    [[ "$output" == *"borg link"* ]] || false
    [[ "$output" == *"was retired"* ]] || false
}

@test "contract: the recon MACHINE surface survives the retirement (AC1)" {
    # THE SURVIVAL CONTROL. Without it, "bare recon dies" is satisfied by deleting the verb
    # outright, which is the one implementation of this change that breaks four other bats cases,
    # the /borg-link recon reference, and the merge-tree pipeline.
    #
    # ASSERT ON THE MESSAGE, NOT ON THE EXIT CODE, for --json: setup_temp_dirs neutralizes
    # BORG_RECON_ADAPTER_PATH to an empty directory, so the ENGINE's own "no recon adapters found"
    # die is what a healthy machine surface produces here — and it is the proof the engine was
    # reached at all, because the retirement gate fires in borg.zsh before any Python runs and says
    # something else entirely. (The two #113 cases above run --adapters with the real search path.)
    printf '%s' '{"repositories":{}}' > "$BORG_REGISTRY"

    run_zsh_borg recon --json
    [[ "$output" != *"was retired"* ]] || false
    [[ "$output" == *"no recon adapters found"* ]] || false

    run_zsh_borg recon --adapters
    [ "$status" -eq 0 ]
    [[ "$output" != *"was retired"* ]] || false
    [[ "$output" == *"No recon adapters found on:"* ]] || false
}

@test "contract: recon --help is the retirement's discoverability path, not a dead end (AC1)" {
    # `--help` is the one shape a human who typed `borg recon` out of habit will try next, and after
    # S4 it is NEW user-facing output with no other coverage: the three cases above run bare recon,
    # a lone modifier, and the two machine flags. Drop the `-h|--help)` arm and `--help` falls to the
    # `*)` catch-all, which prints "unknown flag '--help' (see borg recon --help)" -- an instruction
    # to re-run the command that just failed -- at exit 1, with no mention of `borg link`. The whole
    # suite stays green through that. The 2026-08-10 removal this retirement is modeled on is pinned
    # by cli_smoke.bats for exactly this reason.
    run_zsh_borg recon --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"borg link"* ]] || false
    [[ "$output" == *"--json"* ]] || false
    [[ "$output" == *"--adapters"* ]] || false
    [[ "$output" != *"unknown flag"* ]] || false

    run_zsh_borg recon -h
    [ "$status" -eq 0 ]
    [[ "$output" == *"borg link"* ]] || false
}

@test "contract: every runnable borg-recon line in the recon reference carries a machine flag (AC1)" {
    # THE CONSUMER THE RETIREMENT SPARED, GATED. skills/borg-link/references/recon.md is named in three
    # comments in this change as the reason the engine survives, and it is the one file carrying a
    # pass-through flag list. Before S4 it authorized `--since`/`--projects`/`--sources` as
    # standalone flags; every one of those shapes now dies at exit 1, and the failure is invisible to
    # every other test here because the skill is prose an agent reads at RUNTIME.
    #
    # FENCED CODE BLOCKS ONLY. The prose deliberately quotes the retired shapes as counter-examples
    # ("never `borg recon --since ...`"), so a whole-file grep would be permanently red. The fenced
    # blocks are what an agent copies.
    run awk '/^```/{f=!f; next} f && /borg recon/' \
        "${BATS_TEST_DIRNAME}/../skills/borg-link/references/recon.md"
    [ "$status" -eq 0 ]
    # ANTI-VACUITY: a skill that stopped invoking the engine at all would otherwise pass.
    [ "${#lines[@]}" -ge 1 ]
    local l
    for l in "${lines[@]}"; do
        [[ "$l" == *"--json"* || "$l" == *"--adapters"* ]] \
            || { echo "retired recon shape in recon.md: $l" >&2; false; }
    done
}

# PROJECT_PLAN.md asks for this mechanically: "bats asserts `borg help` is net one command shorter
# than at plan start."
#
# WHY 26, AND HOW TO RE-DERIVE IT. Plan start is `b984616^` (= 638b7c4), the parent of the commit
# that landed PROJECT_PLAN.md. 638b7c4's own subject says "feat(S4): land the viz-program manifest"
# — that is a DIFFERENT plan's S4; it is the plan-start ref by ancestry, not by name. Both it and
# the pre-S4 HEAD render 27 COMMANDS entries:
#     git show 638b7c4:borg.zsh | awk '/^  COMMANDS$/{f=1;next} f && /^  [A-Z]/{f=0} \
#                                      f && /^    [a-z]/{n++} END{print n+0}'   # -> 27
# S4 deletes exactly one entry (`recon`, plus its five 26-space continuation lines) and adds no
# verb. 27 - 1 = 26. If this goes red, ask which entry moved, not what the number is.
#
# WHY A COUNT AND NOT A SUBSTRING. cli_smoke.bats records the exact trap from the 2026-08-10
# removal: `[[ "$output" == *"ls"* ]]` stayed green afterwards because the REMOVED block still names
# the removed commands. "recon" likewise still appears in `borg help` after S4 — in the REMOVED
# block and in `program`'s `--recon <file>` line. Only a count discriminates.
#
# WHY THE SECTION SLICE. `borg help | grep -c '^    [a-z]'` over the WHOLE output is 32, not 27: the
# REMOVED body and the four STATUS entries share the 4-space entry shape. The awk range is what
# keeps this honest, and `^  [A-Z]` (any section header) rather than `^  REMOVED` is what keeps it
# honest if the REMOVED heading is ever retitled again.
@test "contract: borg help is net one command shorter than at plan start (AC1)" {
    # 25 SINCE THE 2026-08-27 RETIREMENT, and the criterion is still satisfied: AC1 asks for "net one
    # command shorter than at plan start", which is a FLOOR on shrinkage, not a target to hit exactly.
    # 27 at plan start, -1 for `recon` (S4), -1 for `watch`
    # (2026-08-27-retire-unused-link-surfaces.md: zero typed invocations in six months of shell
    # history). No verb has been added at any point. If this goes red, ask which entry moved.
    #
    # STILL 25 AFTER 2026-08-31 (AC7). `program` became `chain` — a RENAME, so the count is unchanged
    # by construction. That was the deciding reason not to delete the verb: deletion yields 24 and
    # turns this red, which then invites re-deriving the constant instead of asking what moved. The
    # old name lives on as a die-arm in the dispatch and a REMOVED tombstone, and neither is inside
    # the COMMANDS slice this awk counts.
    #
    # 26 SINCE 2026-09-28, AND THIS IS THE FIRST VERB EVER ADDED — which is why the sentence above
    # said none had been. `checkpoint-name` is AC1 of 2026-09-28-state-hygiene-reader-census: the
    # checkpoint filename now comes from code instead of from a `date` call in
    # skills/borg-link-up/SKILL.md, because minute resolution plus a directory-scoped existence
    # guard let two worktrees of one clone write the same filename with different bodies (measured:
    # three such pairs, two inside the same minute).
    #
    # 28 SINCE 2026-10-12: `resume` (borg-resume v2, slice S14: status, cancel, run, pause) is the next deliberate
    # addition and a thin delegate to bin/borg-resume. The floor reading above still holds.
    #
    # 29 SINCE 2026-10-13: `pr` (gate, merge-train) is a deliberate addition, a thin delegate to
    # borg_core/gh/cli.py (shell-command-hygiene directive, slice V1). The floor reading still holds.
    #
    # 30 SINCE 2026-10-14: `checkpoint-prepare` is a deliberate addition, the host half of the link-up cost fix
    # (docs/plans/assimilated/2026-10-14-link-up-prepare.md, slice S1). It sits beside `checkpoint-name`. The floor
    # reading still holds.
    #
    # 31 SINCE 2026-11-02: `handoff` (write, check) is a deliberate addition, the writer and lint of the Queen's
    # one-PR-thread handoff (#504). It is the one place a handoff's PR count and stop condition can be checked
    # when the file is made. The floor reading still holds.
    #
    # 32 SINCE 2026-11-30: `plan` (slug, children, directive, next, unlink-shipped) is a deliberate addition, a thin
    # delegate to lib/promote-next.sh so a skill calls the plan helpers by name instead of sourcing a
    # repository-relative lib/ that only borg-collective has (#551). The floor reading still holds.
    #
    # 33 SINCE 2026-12-03: `canary` is a deliberate addition, a thin delegate to bin/borg-canary (research #586).
    # The floor reading still holds.
    #
    # 34 SINCE 2026-12-04: `chores` is a deliberate addition, a thin wrapper over borg_core.chores.cli (chores before push).
    # The floor reading still holds.
    #
    # 35 SINCE 2026-12-10: `recall` (archive) is a deliberate addition, a thin wrapper over borg_core.recall.archive
    # (past-session recall R1a, #649). The floor reading still holds.
    #
    # STILL 35 SINCE 2026-12-13: R2b's search verbs (<terms>, show, rebuild, stats, bench) are continuation lines under
    # the one `recall` entry, not a second entry: the verb already counted. The floor reading still holds.
    #
    # THE CRITERION IS STILL MET, and that is why the constant moves rather than the assertion.
    # AC1 asked for "net one command shorter than at plan start" — 27 at plan start, so anything
    # at or below 26 satisfies it, and the comment above already records that this is a FLOOR on
    # shrinkage and not a target. Moving 25 -> 26 is the honest bookkeeping for a deliberate
    # addition (26 -> 27 for `borg window`, 2026-10); widening the assertion to a range would delete
    # the very property that made this test catch the addition in the first place. It went red, it asked which entry moved, and the
    # answer is on the line above. Keep it exact.
    run bash -c "zsh '$BORG' help | awk '/^  COMMANDS\$/{f=1;next} f && /^  [A-Z]/{f=0} f && /^    [a-z]/{n++} END{print n+0}'"
    [ "$status" -eq 0 ]
    [ "$output" = "35" ]
}

# The count alone reaches 26 if someone deletes `doctor` instead of `recon` — and four dispatch
# verbs (color, image, focus, vinculum) have no COMMANDS entry, so a well-meaning "document these
# while I'm here" edit cancels the arithmetic in the other direction. This names the entry.
@test "contract: recon is gone from COMMANDS and named in REMOVED (AC1)" {
    run bash -c "zsh '$BORG' help | awk '/^  COMMANDS\$/{f=1;next} f && /^  [A-Z]/{f=0} f && /^    [a-z]/{print \$1}'"
    [ "$status" -eq 0 ]
    [[ "$output" != *recon* ]] || false
    [[ "$output" == *link* ]] || false
    [[ "$output" == *doctor* ]] || false

    run bash -c "zsh '$BORG' help | sed -n '/^  REMOVED/,/^  HOTKEY/p'"
    [ "$status" -eq 0 ]
    [[ "$output" == *recon* ]] || false
    [[ "$output" == *"borg link"* ]] || false
}

# ── guards #113: zsh-only adapter discovery ──────────────────────────────────
# THE regression gate for this whole file. Under bash this passed for weeks while being broken in
# zsh. Asserting the shipped reference adapter is discovered exercises _recon_lib_dir() (bug 1) and
# the colon-path split (bug 2) together, in the interpreter where both failed.

@test "contract: recon discovers the repo's shipped github adapter under zsh (#113)" {
    run zsh -c "unset BORG_RECON_ADAPTER_PATH; '$BORG' recon --adapters"
    [ "$status" -eq 0 ]
    [[ "$output" == *"github"* ]] || false
    [[ "$output" != *"No recon adapters found"* ]] || false
}

@test "contract: recon adapter path resolves an absolute repo dir, never '.' (#113)" {
    run zsh -c "unset BORG_RECON_ADAPTER_PATH; '$BORG' recon --adapters"
    [[ "$output" != *":./recon/adapters"* ]] || false
    [[ "$output" != *" ./recon"* ]] || false
}

# ── guards #114: BSD-vs-GNU stat, only observable on a real BSD userland ──────
# `stat -f %m` is BSD, `stat -c %Y` is GNU. A `bsd || gnu` chain is broken on GNU because GNU's -f
# prints a filesystem block to STDOUT before failing, so command substitution captured garbage
# concatenated with the real epoch. This test is meaningful on the macOS leg specifically: it proves
# the mtime helper returns a usable integer on whichever userland is running it.

@test "contract: file-mtime helper returns a plain integer on this platform (#114)" {
    local probe="${BATS_TEST_TMPDIR}/probe"
    touch "$probe"
    run zsh -c "set -- help; source '$BORG' >/dev/null 2>&1; _borg_file_mtime '$probe'"
    [ "$status" -eq 0 ]
    [[ "$output" =~ ^[0-9]+$ ]] || false
}

@test "contract: file-mtime helper fails cleanly on a missing file, printing nothing" {
    run zsh -c "set -- help; source '$BORG' >/dev/null 2>&1; _borg_file_mtime '/no/such/file/here'"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

# ── blocking guards must still block ─────────────────────────────────────────
# The three PreToolUse guards are the only interrupts that pass the Phase-2 D4 four-part test
# (urgent, actionable, judgment-requiring, user-visible). If one silently stops blocking, the
# advisory-nudge noise would be the least of the problems.

@test "contract: bash-guard blocks a destructive rm and exits non-zero" {
    local hook="${BATS_TEST_DIRNAME}/../hooks/bash-guard.sh"
    run bash -c "printf '%s' '{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -rf /\"}}' | '$hook'"
    [ "$status" -ne 0 ] || [[ "$output" == *"deny"* ]] || [[ "$output" == *"block"* ]] || false
}

@test "contract: hooks exit 0 on empty stdin (fail-open contract)" {
    for h in borg-link-up borg-link-down borg-notify tool-count-nudge pre-commit-remind; do
        local hook="${BATS_TEST_DIRNAME}/../hooks/${h}.sh"
        if [ -f "$hook" ]; then
            run bash -c "printf '' | '$hook'"
            [ "$status" -eq 0 ]
        fi
    done
}

@test "contract: tool-count-nudge at 75 calls suggests /borg-review and a fresh session after /borg-link-up" {
    export XDG_CACHE_HOME="${BATS_TEST_TMPDIR}/cache"
    mkdir -p "${XDG_CACHE_HOME}/borg"
    printf '74' > "${XDG_CACHE_HOME}/borg/tool-count-nudge-sid"
    local hook="${BATS_TEST_DIRNAME}/../hooks/tool-count-nudge.sh"
    run bash -c "printf '%s' '{\"session_id\":\"nudge-sid\"}' | '$hook'"
    [ "$status" -eq 0 ]
    local ctx
    ctx="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')"
    [[ "$ctx" == *"/borg-review"* ]] || false
    [[ "$ctx" == *"/borg-link-up"* ]] || false
    [[ "$ctx" == *"fresh session"* ]] || false
    [[ "$ctx" == *"re-reads its whole history every turn"* ]] || false
    [ "${#ctx}" -lt 300 ]
}

# ══════════════════════════════════════════════════════════════════════════════
# PART 3 / C4 GATE CLOSURE (2026-08-12) — contract coverage for every remaining borg.zsh dispatch
# arm. Four groups drafted these in parallel against disjoint command sets; this integration pass
# re-read every cmd_* implementation against the drafted assertions (not just the groups' own
# self-reports) and fixed one recurring safety gap before merging: several drafted tests wrote a
# mock tmux/docker binary into $MOCK_BIN via setup_mock_bin but never exported BORG_PATH_PREFIX.
# borg.zsh resets $PATH from scratch at its own line 15 and ONLY honors BORG_PATH_PREFIX for
# prepending — plain `export PATH=...` from a test (which is all setup_mock_bin does on its own) is
# silently discarded by borg.zsh's own PATH reset, so those tests would have silently fallen through
# to the REAL system tmux/docker on PATH instead of the mock. That is the exact incident shape
# CRITICAL SAFETY RULE #2 exists to prevent — e.g. `borg add`/`borg color` unconditionally call
# `borg_tmux_window_exists`, which is a real (if read-only) `tmux has-session`/`list-windows` query
# against WHATEVER tmux session happens to be live on the machine running the suite; `borg color`'s
# live-window variant would have gone further and issued real `tmux set-option` calls against a real
# window if one happened to match the test's repository name. Every mock in this section is now paired
# with an explicit `export BORG_PATH_PREFIX="$MOCK_BIN"`, matching the established precedent in
# tests/doctor.bats and tests/briefing.bats. Each group's documented "honest gaps" are preserved
# verbatim as comments near the relevant tests rather than silently dropped.
# ══════════════════════════════════════════════════════════════════════════════

# Shared tmux mock, used by several tests below (registry CRUD's `next`, and the whole
# tmux/session-interactive block). Logs every invocation (space-joined args) as one line to $TRACE
# and returns scripted responses for has-session / list-windows; everything else defaults to a
# harmless success. Same fake-executable-on-$MOCK_BIN convention as tests/drone_pane.bats. Tests
# that only need a single canned response (a cancelling fzf, a bare "no session" stub, a one-off
# docker/launchctl fake) still write their own narrower inline mock rather than overloading this one
# — reusing it there would mean immediately overwriting most of its behavior anyway.
#   TMUX_MOCK_HAS_SESSION=1   -> has-session succeeds (session already alive)
#   TMUX_MOCK_WINDOWS="a b"   -> list-windows prints these (one per line)
#   TMUX_MOCK_PANES="cmd\tdir" -> `list-panes -a` (the status deriver's read) prints these lines
_mock_tmux() {
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
echo "tmux $*" >> "$TRACE"
case "$1" in
    has-session)
        [ "${TMUX_MOCK_HAS_SESSION:-0}" = "1" ] && exit 0 || exit 1 ;;
    list-windows)
        printf '%s\n' "${TMUX_MOCK_WINDOWS:-}" ;;
    list-panes)
        [[ " $* " == *" -a "* ]] && { printf '%s\n' "${TMUX_MOCK_PANES:-}"; exit 0; }
        echo "0 %1" ;;
    display-message)
        echo "mock-window" ;;
    *)
        exit 0 ;;
esac
EOF
    chmod +x "$MOCK_BIN/tmux"
}

# ── registry CRUD: next, scan, add, rm, pin, unpin, color, image ─────────────

# cmd_next (borg.zsh:1074). Reads borg_registry_with_state, scores/sorts repositories via jq, prints the
# top pick or "All clear". No unit-level test of this scoring exists anywhere else in tests/, so
# these are real behavioral checks, not just dispatch smoke. Every fixture repository uses path:null so
# _borg_read_directives is a no-op, keeping the test inside the sandbox. NOTE: borg_registry_with_state
# unconditionally calls _borg_live_windows (inside borg_reap_overlay) once per invocation, regardless
# of whether any repository is active/waiting or the registry is empty — so even these read-mostly tests
# reach real tmux unless mocked; a bare "no live session" stub is enough since neither fixture repository
# is ever active/waiting.

@test "contract: next on an empty registry says all clear and exits 0" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$MOCK_BIN/tmux"

    run_zsh_borg next
    [ "$status" -eq 0 ]
    [[ "$output" == *"All clear"* ]] || false
}

@test "contract: next surfaces the pinned repository over an unpinned one" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$MOCK_BIN/tmux"

    printf '%s' '{"repositories":{"alpha":{"path":null,"pinned":false},"zulu-pinned":{"path":null,"pinned":true}}}' > "$BORG_REGISTRY"
    run_zsh_borg next
    [ "$status" -eq 0 ]
    [[ "$output" == *"Next up: zulu-pinned"* ]] || false
    [[ "$output" == *"[pinned]"* ]] || false
}

# --switch is only exercised here in the trivial empty-registry branch (tmux display-message with
# 2>/dev/null || true). The non-trivial --switch path calls _borg_do_switch, which is shared plumbing
# for the `switch` command — that command's own tests below own deeper coverage of it, so it isn't
# duplicated here; this just proves the --switch flag itself dispatches cleanly under real zsh.
@test "contract: next --switch on an empty registry exits 0 without needing a live tmux session" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$MOCK_BIN/tmux"

    run_zsh_borg next --switch
    [ "$status" -eq 0 ]
}

# cmd_scan (borg.zsh:838) fans out over claude/coco/desktop session-history sources and then, for
# every ALREADY-REGISTERED repository, shells out to python3 summarize.py. Path-skip/discovery logic
# already has real unit coverage in tests/registry.bats (borg_scan_path_should_skip: 6 cases). The
# minimal safe CLI contract here is proving dispatch reaches cmd_scan and completes cleanly under a
# fully sandboxed/empty HOME — with zero registered repositories and the claude/coco session logs absent
# under the sandboxed HOME, both the discovery loop and the summarize.py refresh loop have zero
# iterations, so no external process or real ~/.claude data is ever touched, and no tmux mock is
# needed either (cmd_scan reads the raw registry, not the state-overlaid/tmux-touching one).
#
# HONEST GAP (from the drafting group, preserved): full source-discovery/path-skip logic itself is
# not re-tested here — that's already covered in tests/registry.bats and re-testing it would mean
# faking real ~/.claude session-history files, which is more than a CLI dispatch contract needs.

@test "contract: scan dispatches under zsh and completes cleanly on an empty sandboxed HOME" {
    run_zsh_borg scan
    [ "$status" -eq 0 ]
    [[ "$output" == *"Scanning Claude session history"* ]] || false
    [[ "$output" == *"No new repositories found"* ]] || false
}

@test "contract: scan --no-llm still dispatches and exits 0" {
    run_zsh_borg scan --no-llm
    [ "$status" -eq 0 ]
}

# cmd_add (borg.zsh:946) calls borg_tmux_window_exists unconditionally, which shells out to real
# tmux. Mocked per this suite's established convention (see tests/drone_pane.bats) so the test never
# depends on, or touches, any real tmux session/window on the host. has-session always fails here (no
# live window), which is the common case for a freshly-registered repository.
#
# HONEST GAP (from the drafting group, preserved): cmd_add has no invalid-argument failure branch at
# all by design — `local ppath="${1:-$PWD}"` accepts any string, including a nonexistent path, and
# always "succeeds" (realpath falls back to echoing the raw string on failure). So unlike rm/pin/
# unpin/color, there is no clean-failure-on-bad-arg contract to test for `add`.
#
# FORMER BUG, fixed on purpose (issue #306): cmd_add used to exit 1 for a freshly-added repository with no
# Claude session (the common case), so `borg add <path> && ...` silently skipped the second command. It
# now exits 0 whenever registration succeeds; a genuine failure (the --name collision below) still exits 1.

@test "contract: add registers a new repository keyed by the directory basename and exits 0 with no Claude session" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "has-session" ] && exit 1
exit 0
EOF
    chmod +x "$MOCK_BIN/tmux"

    local proj_dir="${BATS_TEST_TMPDIR}/sample-repository"
    mkdir -p "$proj_dir"

    run_zsh_borg add "$proj_dir"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Registered: sample-repository"* ]] || false

    run jq -e '.' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]

    run jq -r '.repositories["sample-repository"].path' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]
    [[ "$output" == *"/sample-repository" ]] || false

    run jq -r '.repositories["sample-repository"].source' "$BORG_REGISTRY"
    [ "$output" = "cli" ]
}

@test "contract: add --name registers under that name; a path held under another name is a no-op (exit 0), or a real error (exit 1) with --name" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "has-session" ] && exit 1
exit 0
EOF
    chmod +x "$MOCK_BIN/tmux"

    local proj_dir="${BATS_TEST_TMPDIR}/monorepo/widget-kit"
    mkdir -p "$proj_dir"

    run_zsh_borg add "$proj_dir" --name widgets
    [ "$status" -eq 0 ]
    [[ "$output" == *"Registered: widgets"* ]] || false

    run_zsh_borg add "$proj_dir"
    [ "$status" -eq 0 ]
    [[ "$output" == *"'widgets'"* ]] || false

    run_zsh_borg add "$proj_dir" --name gadgets
    [ "$status" -eq 1 ]
    [[ "$output" == *"'widgets'"* ]] || false

    run jq -r '.repositories | keys | join(",")' "$BORG_REGISTRY"
    [ "$output" = "widgets" ]
}

@test "contract: add with no path argument registers the current directory and exits 0 with no Claude session" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "has-session" ] && exit 1
exit 0
EOF
    chmod +x "$MOCK_BIN/tmux"

    local proj_dir="${BATS_TEST_TMPDIR}/cwd-repository"
    mkdir -p "$proj_dir"

    run zsh -c "cd '$proj_dir' && '$BORG' add"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Registered: cwd-repository"* ]] || false

    run jq -r '.repositories["cwd-repository"].path' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]
    [[ "$output" == *"/cwd-repository" ]] || false
}

# cmd_rm (borg.zsh:993) never shells out (pure registry read/write), so no mocking is needed.

@test "contract: rm removes an existing repository from the registry" {
    printf '%s' '{"repositories":{"keep-me":{"path":"/tmp/keep"},"drop-me":{"path":"/tmp/drop"}}}' > "$BORG_REGISTRY"
    run_zsh_borg rm drop-me
    [ "$status" -eq 0 ]
    [[ "$output" == *"Removed: drop-me"* ]] || false

    run jq -e '.repositories | has("drop-me") | not' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]
    run jq -e '.repositories | has("keep-me")' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]
}

@test "contract: rm with no repository argument fails cleanly without touching the registry" {
    printf '%s' '{"repositories":{"keep-me":{"path":"/tmp/keep"}}}' > "$BORG_REGISTRY"
    run_zsh_borg rm
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage: borg rm"* ]] || false

    run jq -e '.repositories | has("keep-me")' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]
}

@test "contract: rm of an unregistered repository dies cleanly and leaves the registry valid" {
    printf '%s' '{"repositories":{"keep-me":{"path":"/tmp/keep"}}}' > "$BORG_REGISTRY"
    run_zsh_borg rm ghost-repository
    [ "$status" -ne 0 ]
    [[ "$output" == *"not in registry"* ]] || false

    run jq -e '.' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]
    run jq -e '.repositories | has("keep-me")' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]
}

# cmd_pin/cmd_unpin (borg.zsh:1189, 1197) are pure registry read/write; no mocking needed.

@test "contract: pin sets pinned=true on an existing repository" {
    printf '%s' '{"repositories":{"alpha":{"path":"/tmp/alpha","pinned":false}}}' > "$BORG_REGISTRY"
    run_zsh_borg pin alpha
    [ "$status" -eq 0 ]
    [[ "$output" == *"Pinned: alpha"* ]] || false

    run jq -r '.repositories.alpha.pinned' "$BORG_REGISTRY"
    [ "$output" = "true" ]
}

@test "contract: pin of an unregistered repository dies cleanly without corrupting the registry" {
    printf '%s' '{"repositories":{"alpha":{"path":"/tmp/alpha"}}}' > "$BORG_REGISTRY"
    run_zsh_borg pin ghost
    [ "$status" -ne 0 ]
    [[ "$output" == *"not in registry"* ]] || false

    run jq -e '.repositories.alpha' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]
}

@test "contract: pin with no argument falls back to the cwd basename and fails cleanly if unregistered" {
    local proj_dir="${BATS_TEST_TMPDIR}/unregistered-cwd"
    mkdir -p "$proj_dir"
    printf '%s' '{"repositories":{}}' > "$BORG_REGISTRY"

    run zsh -c "cd '$proj_dir' && '$BORG' pin"
    [ "$status" -ne 0 ]
    [[ "$output" == *"not in registry"* ]] || false
}

@test "contract: unpin sets pinned=false on an existing repository" {
    printf '%s' '{"repositories":{"alpha":{"path":"/tmp/alpha","pinned":true}}}' > "$BORG_REGISTRY"
    run_zsh_borg unpin alpha
    [ "$status" -eq 0 ]
    [[ "$output" == *"Unpinned: alpha"* ]] || false

    run jq -r '.repositories.alpha.pinned' "$BORG_REGISTRY"
    [ "$output" = "false" ]
}

@test "contract: unpin of an unregistered repository dies cleanly without corrupting the registry" {
    printf '%s' '{"repositories":{"alpha":{"path":"/tmp/alpha"}}}' > "$BORG_REGISTRY"
    run_zsh_borg unpin ghost
    [ "$status" -ne 0 ]
    [[ "$output" == *"not in registry"* ]] || false

    run jq -e '.repositories.alpha' "$BORG_REGISTRY"
    [ "$status" -eq 0 ]
}

# cmd_color (borg.zsh:1001) writes the registry field unconditionally, then, only if a matching live
# tmux window exists, also shells out to `tmux set-option` twice. Both tmux mocks follow the
# established convention in tests/drone_pane.bats (fake executable on $MOCK_BIN, invocations logged
# to a trace file), paired with BORG_PATH_PREFIX so borg.zsh's own PATH reset actually resolves to
# the mock instead of a real tmux binary — without it, the live-window variant below would issue real
# `tmux set-option` calls against a real window if one happened to match "alpha".

@test "contract: color sets a repository's color field in the registry" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "has-session" ] && exit 1
exit 0
EOF
    chmod +x "$MOCK_BIN/tmux"

    printf '%s' '{"repositories":{"alpha":{"path":"/tmp/alpha"}}}' > "$BORG_REGISTRY"
    run_zsh_borg color alpha blue
    [ "$status" -eq 0 ]
    [[ "$output" == *"Color for alpha"*"blue"* ]] || false
    [[ "$output" != *"Applied to live tmux window"* ]] || false

    run jq -r '.repositories.alpha.color' "$BORG_REGISTRY"
    [ "$output" = "blue" ]
}

@test "contract: color also applies to a live matching tmux window" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/tmux-trace.log"
    : > "$TRACE"
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
echo "tmux $*" >> "$TRACE"
case "$1" in
    has-session) exit 0 ;;
    list-windows) echo "alpha" ;;
    set-option) exit 0 ;;
esac
exit 0
EOF
    chmod +x "$MOCK_BIN/tmux"

    printf '%s' '{"repositories":{"alpha":{"path":"/tmp/alpha"}}}' > "$BORG_REGISTRY"
    run_zsh_borg color alpha green
    [ "$status" -eq 0 ]
    [[ "$output" == *"Applied to live tmux window."* ]] || false

    run grep -c '^tmux set-option' "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}

@test "contract: color with missing arguments dies cleanly with usage" {
    printf '%s' '{"repositories":{"alpha":{"path":"/tmp/alpha"}}}' > "$BORG_REGISTRY"
    run_zsh_borg color alpha
    [ "$status" -ne 0 ]
    [[ "$output" == *"Usage: borg color"* ]] || false
}

@test "contract: color of an unregistered repository dies cleanly" {
    printf '%s' '{"repositories":{}}' > "$BORG_REGISTRY"
    run_zsh_borg color ghost blue
    [ "$status" -ne 0 ]
    [[ "$output" == *"Unknown repository: ghost"* ]] || false
}

# cmd_image (borg.zsh:1013) build/push/pull all shell out to real `docker`, and push/pull can also
# require BORG_IMAGE_REGISTRY plus an interactive confirmation prompt. `build` is contract-tested
# with a mocked docker (same tests/drone_pane.bats convention, paired with BORG_PATH_PREFIX — without
# it this test would invoke a REAL `docker build` on the host) so a real image build never runs. push
# is contract-tested only on its "registry unset" die path — the safe minimum per safety rule 5: it
# proves dispatch reaches the push subcommand and fails cleanly BEFORE the interactive confirm/real
# docker-push step, without ever needing to fake stdin or touch a registry.
#
# HONEST GAP (from the drafting group, preserved): `image push`/`image pull` with BORG_IMAGE_REGISTRY
# actually SET are not tested at all. That path requires either a real `docker push`/`pull` against a
# real registry, or faking an interactive `read -r` confirmation prompt (push only) plus a mocked
# docker — deeper than a single contract test justifies; the "registry unset" die path already proves
# dispatch reaches the subcommand and fails before anything real happens. `image pull` has zero
# coverage beyond what push's shared "registry unset" branch already demonstrates (both subcommands
# hit the identical `[[ -z "$registry" ]] && die ...` line).

@test "contract: image with no subcommand prints usage and exits 0" {
    run_zsh_borg image
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: borg image <build|push|pull>"* ]] || false
}

@test "contract: image push dies cleanly when BORG_IMAGE_REGISTRY is unset, never touching docker" {
    run zsh -c "unset BORG_IMAGE_REGISTRY; '$BORG' image push"
    [ "$status" -ne 0 ]
    [[ "$output" == *"BORG_IMAGE_REGISTRY not set"* ]] || false
}

@test "contract: image build dispatches to a mocked docker build with the local tag" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/docker-trace.log"
    : > "$TRACE"
    cat > "$MOCK_BIN/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >> "$TRACE"
exit 0
EOF
    chmod +x "$MOCK_BIN/docker"

    run zsh -c "unset BORG_IMAGE_REGISTRY; '$BORG' image build"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Built: devcontainer-base:local"* ]] || false

    run grep -c '^docker build' "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]

    run grep -c 'devcontainer-base:local' "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}

# ── reporting / read-only: nanoprobes, nanoprobe-log, spend, doctor, reap, ───────────────────────
# ── reap-worktrees, vinculum ──────────────────────────────────────────────────────────────────────

@test "contract: nanoprobes reports cleanly when agents.jsonl is absent" {
    run_zsh_borg nanoprobes
    [ "$status" -eq 0 ]
    [[ "$output" == *"No nanoprobes recorded yet."* ]] || false
    [[ "$output" != *"unknown command"* ]] || false
}

# CORRECTED 2026-08-12. An earlier version of this comment said this test relies on BSD `tail -r`
# and "would fail" on a GNU/Linux runner, treating that as acceptable by analogy with the #114
# stat split. It was not acceptable: the ubuntu `test` job runs `bats tests/*.bats`, which includes
# this file, so these tests ran on Linux and turned main red from the commit that added them.
#
# More importantly the analogy was backwards. #114's lesson was that a silently-empty result from a
# wrong-platform tool is a BUG, not a platform caveat to test around — `tail -r` on GNU emits
# nothing and exits nonzero with stderr suppressed, so `borg nanoprobes`/`nanoprobe-log`/`spend`/
# `watch` all rendered empty on Linux while looking like "no records yet". Fixed at the source via
# `_borg_reverse_lines` (borg.zsh); these tests now pass on both userlands and the ubuntu run is a
# deliberate portability canary rather than a known-failing duplicate.
@test "contract: nanoprobes renders fixture rows newest-first under zsh" {
    local log="$BORG_DIR/agents.jsonl"
    printf '{"id":"aaaa1111-1111-1111-1111-111111111111","agent_type":"borg-nanoprobe","summary":"Did the older thing","finished_at":"2026-08-01T10:00:00Z"}\n' > "$log"
    printf '{"id":"bbbb2222-2222-2222-2222-222222222222","agent_type":"borg-scout","summary":"Did the newer thing","finished_at":"2026-08-02T10:00:00Z"}\n' >> "$log"

    run_zsh_borg nanoprobes
    [ "$status" -eq 0 ]
    [[ "$output" == *"aaaa1111"* ]] || false
    [[ "$output" == *"bbbb2222"* ]] || false
    [[ "$output" == *"borg-nanoprobe"* ]] || false
    [[ "$output" == *"borg-scout"* ]] || false
    # Newest (bbbb2222) must render before the older (aaaa1111) row.
    [[ "$output" == *"bbbb2222"*"aaaa1111"* ]] || false
}

@test "contract: np alias reaches the same nanoprobes rendering as the full name" {
    local log="$BORG_DIR/agents.jsonl"
    printf '{"id":"cccc3333-3333-3333-3333-333333333333","agent_type":"borg-reviewer","summary":"np alias probe","finished_at":"2026-08-03T10:00:00Z"}\n' > "$log"

    run_zsh_borg np
    [ "$status" -eq 0 ]
    [[ "$output" == *"cccc3333"* ]] || false
    [[ "$output" == *"borg-reviewer"* ]] || false
}

@test "contract: nanoprobe-log with no argument errors with usage, no log needed" {
    run_zsh_borg nanoprobe-log
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage: borg nanoprobe-log"* ]] || false
}

@test "contract: nanoprobe-log errors cleanly when agents.jsonl is absent" {
    run_zsh_borg nanoprobe-log some-id
    [ "$status" -ne 0 ]
    [[ "$output" == *"no nanoprobes recorded yet"* ]] || false
}

@test "contract: nanoprobe-log cats the transcript file when transcript_path exists" {
    local log="$BORG_DIR/agents.jsonl"
    local transcript="${BATS_TEST_TMPDIR}/transcript-dddd.txt"
    printf 'TRANSCRIPT-CONTENT-MARKER-12345\n' > "$transcript"
    printf '{"id":"dddd4444-4444-4444-4444-444444444444","agent_type":"borg-nanoprobe","summary":"has a transcript","finished_at":"2026-08-04T10:00:00Z","transcript_path":"%s"}\n' \
        "$transcript" > "$log"

    run_zsh_borg nanoprobe-log dddd4444
    [ "$status" -eq 0 ]
    [[ "$output" == *"TRANSCRIPT-CONTENT-MARKER-12345"* ]] || false
}

@test "contract: nanoprobe-log falls back to printing the JSON entry when no transcript_path" {
    local log="$BORG_DIR/agents.jsonl"
    printf '{"id":"eeee5555-5555-5555-5555-555555555555","agent_type":"borg-scout","summary":"no transcript here","finished_at":"2026-08-05T10:00:00Z"}\n' > "$log"

    run_zsh_borg nanoprobe-log eeee5555
    [ "$status" -eq 0 ]
    [[ "$output" == *'"agent_type": "borg-scout"'* ]] || false
}

@test "contract: nanoprobe-log errors cleanly on an id prefix with no match" {
    local log="$BORG_DIR/agents.jsonl"
    printf '{"id":"ffff6666-6666-6666-6666-666666666666","agent_type":"borg-nanoprobe","summary":"irrelevant","finished_at":"2026-08-06T10:00:00Z"}\n' > "$log"

    run_zsh_borg nanoprobe-log zzznotfound
    [ "$status" -ne 0 ]
    [[ "$output" == *"no nanoprobe matching 'zzznotfound'"* ]] || false
}

@test "contract: nanoprobe-log resolves an ambiguous prefix to the newest matching entry" {
    local log="$BORG_DIR/agents.jsonl"
    printf '{"id":"dupe1234-aaaa-older","agent_type":"borg-scout","summary":"OLDER-MARKER","finished_at":"2026-08-01T10:00:00Z"}\n' > "$log"
    printf '{"id":"dupe1234-bbbb-newer","agent_type":"borg-nanoprobe","summary":"NEWER-MARKER","finished_at":"2026-08-02T10:00:00Z"}\n' >> "$log"

    run_zsh_borg nanoprobe-log dupe1234
    [ "$status" -eq 0 ]
    [[ "$output" == *"NEWER-MARKER"* ]] || false
    [[ "$output" != *"OLDER-MARKER"* ]] || false
}

# cmd_spend already has exhaustive arithmetic/logic coverage in tests/spend.bats, but only via a bare
# `run "$BORG_CMD" spend` invocation that rides the shebang — never an explicit `zsh` interpreter,
# which is this whole suite's invariant. These two are deliberately lean: prove dispatch + render
# under a REAL zsh, not re-prove the math.

@test "contract: spend reports cleanly under zsh when token-spend.jsonl is absent" {
    run_zsh_borg spend
    [ "$status" -eq 0 ]
    [[ "$output" == *"No spend recorded"* ]] || false
    [[ "$output" != *"unknown command"* ]] || false
}

@test "contract: spend renders the main-vs-subagent header under zsh with a fixture" {
    mkdir -p "$HOME/.claude"
    printf '{"schema":1,"ts":"2026-08-01T10:00:00Z","session_id":"s-x","project":"x","cwd":"/x","end_reason":"clear","main":{"by_model":{},"est_cost_usd":5},"subagents":{"by_model":{},"agent_count":0,"est_cost_usd":1},"est_cost_usd":6}\n' \
        > "$HOME/.claude/token-spend.jsonl"

    run_zsh_borg spend
    [ "$status" -eq 0 ]
    [[ "$output" == *"Spend — main vs subagent split"* ]] || false
    [[ "$output" == *"THIS MACHINE only"* ]] || false
}

# cmd_doctor already has extensive coverage of its own launchd/freshness logic in tests/doctor.bats
# via a bare, non-explicit-zsh invocation. This contract test only needs to prove borg.zsh's "doctor"
# arm reaches cmd_doctor under a REAL zsh — mocking launchctl/docker per the drone_pane.bats
# convention so nothing touches the host's real launchd registrations or docker daemon.

@test "contract: doctor arm reaches cmd_doctor under zsh and renders the agent table" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/launchctl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$MOCK_BIN/launchctl"
    cat > "$MOCK_BIN/docker" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$MOCK_BIN/docker"

    run_zsh_borg doctor
    # All 4 launchd agents show MISSING against this empty mock registration list -> overall FAIL.
    [ "$status" -eq 1 ]
    [[ "$output" == *"AGENT"* ]] || false
    [[ "$output" == *"notifyd"* ]] || false
    [[ "$output" == *"MISSING"* ]] || false
    [[ "$output" != *"unknown command"* ]] || false
}

# cmd_reap no longer reaps session status (derive-dont-store S2): every reader derives it from the live panes, so
# a stale state file stays as written and only the missing-directory list remains.

@test "contract: reap reports nothing to reap against an empty registry" {
    run_zsh_borg reap
    [ "$status" -eq 0 ]
    [[ "$output" == *"Nothing to reap"* ]] || false
}

@test "contract: reap writes no state.json for a stale active repository" {
    local proj_dir="${BATS_TEST_TMPDIR}/proj-stale"
    mkdir -p "$proj_dir"
    local sf
    sf=$(state_path_of "$proj_dir" "")
    mkdir -p "${sf%/*}"
    printf '{"status":"active","last_activity":"2020-01-01T00:00:00Z"}' > "$sf"
    printf '{"repositories":{"proj-stale":{"path":"%s","source":"cli"}}}' "$proj_dir" > "$BORG_REGISTRY"

    run_zsh_borg reap
    [ "$status" -eq 0 ]
    [[ "$output" == *"Nothing to reap"* ]] || false
    [[ "$output" != *"Reaped"* ]] || false
    [ "$(jq -r '.status' "$sf")" = "active" ]
}

# cmd_reap_worktrees had no prior CLI-level coverage — tests/reap_worktrees.bats only exercises
# lib/reaper.sh's _borg_worktree_is_stale / _borg_reap_worktrees directly, never the "borg
# reap-worktrees" arm or the registry-lookup wrapper around them. git is used for real here,
# unmocked, on a throwaway scratch repo under BATS_TEST_TMPDIR only — this mirrors the established,
# already-shipped convention in tests/reap_worktrees.bats, which is the only practical way to
# meaningfully exercise `git worktree` reaping; no real/host repo or remote is ever touched.
# BORG_WORKTREE_STATE_DIR is always overridden to a sandboxed path — its real-world default (see
# lib/reaper.sh) is an absolute path under the developer's actual ~/.local/state, and
# cmd_reap_worktrees must never be allowed to fall back to it.

@test "contract: reap-worktrees reports cleanly with no registered repositories" {
    export BORG_WORKTREE_STATE_DIR="${BATS_TEST_TMPDIR}/borg-worktrees"
    run_zsh_borg reap-worktrees
    [ "$status" -eq 0 ]
    [[ "$output" == *"No registered repositories found."* ]] || false
}

@test "contract: reap-worktrees errors cleanly on an unknown repository name" {
    export BORG_WORKTREE_STATE_DIR="${BATS_TEST_TMPDIR}/borg-worktrees"
    run_zsh_borg reap-worktrees no-such-repository
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown repository 'no-such-repository'"* ]] || false
}

@test "contract: reap-worktrees removes an age-expired worktree for a registered repository" {
    export BORG_WORKTREE_STATE_DIR="${BATS_TEST_TMPDIR}/borg-worktrees"
    local repo="${BATS_TEST_TMPDIR}/repo-wt"
    mkdir -p "$repo" "$BORG_WORKTREE_STATE_DIR"
    git -C "$repo" init -q
    git -C "$repo" config user.email "test@test.com"
    git -C "$repo" config user.name "Test"
    echo init > "$repo/file.txt"
    git -C "$repo" add file.txt
    GIT_COMMITTER_DATE=2000-01-01T00:00:00 git -C "$repo" commit -q -m initial --date=2000-01-01T00:00:00

    local repo_name="${repo##*/}"
    mkdir -p "${BORG_WORKTREE_STATE_DIR}/${repo_name}"
    local wt="${BORG_WORKTREE_STATE_DIR}/${repo_name}/feat-expired"
    git -C "$repo" worktree add -q "$wt" -b feat-expired
    touch -t 200001010000 "$wt" "$(git -C "$wt" rev-parse --absolute-git-dir)/index"

    printf '{"repositories":{"repo-wt":{"path":"%s","source":"cli"}}}' "$repo" > "$BORG_REGISTRY"

    run_zsh_borg reap-worktrees repo-wt
    [ "$status" -eq 0 ]
    # KNOWN BUG (found while writing this test, verified directly against a real zsh interpreter, not
    # introduced by it): lib/reaper.sh's removal loop globs "$wt_base"/*/ (trailing slash), so the
    # path it emits keeps that trailing slash; cmd_reap_worktrees's ${wt##*/} basename-strip in
    # borg.zsh therefore always yields an EMPTY worktree name in the "Reaped worktree ..." line (e.g.
    # "Reaped worktree  in repo-wt (stale (>12h))" with two spaces where the name should be).
    # Asserting on that empty segment would be asserting a display bug as a feature, so this test
    # checks the parts of the contract that are actually correct: the reason and repo name render,
    # and the worktree is actually gone on disk. Worth a follow-up ticket to fix `${wt##*/}` (or trim
    # the trailing slash in reaper.sh's printf) so `borg reap-worktrees` prints a useful name — out of
    # scope for this test-coverage pass.
    [[ "$output" == *"Reaped worktree"* ]] || false
    [[ "$output" == *"in repo-wt"* ]] || false
    [[ "$output" == *"stale"* ]] || false
    [[ "$output" == *"1 stale worktree(s) removed"* ]] || false
    [ ! -d "$wt" ]

    git -C "$repo" worktree remove --force "$wt" 2>/dev/null || true
}

# cmd_vinculum's pub/sub/ls/pull verb logic already has exhaustive coverage in tests/vinculum.bats and
# tests/vinculum-watch.bats. This contract test only needs to prove the top-level "vinculum"/"vinc"
# arm reaches cmd_vinculum's verb dispatch under a REAL zsh — using help, default-verb, and
# unknown-verb paths, which touch no tmux/watcher machinery (unlike sub/unsub, already covered
# elsewhere and deliberately not re-tested here). TMUX_PANE is unset defensively, matching
# tests/vinculum-watch.bats's own convention, even though none of the verbs exercised here read it.

@test "contract: vinculum help renders usage under zsh" {
    unset TMUX_PANE
    run_zsh_borg vinculum help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: borg vinculum"* ]] || false
    [[ "$output" != *"unknown command"* ]] || false
}

@test "contract: vinc alias reaches the same dispatch and errors cleanly on an unknown verb" {
    unset TMUX_PANE
    run_zsh_borg vinc bogus-verb
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown verb 'bogus-verb'"* ]] || false
    [[ "$output" == *"borg vinculum help"* ]] || false
}

@test "contract: bare vinculum with no verb defaults to ls and reports no channels" {
    unset TMUX_PANE
    run_zsh_borg vinculum
    [ "$status" -eq 0 ]
    [[ "$output" == *"No channels."* ]] || false
}

# ── tmux/session-interactive: switch, focus, init, claude, cortex-resume ─────────────────────────
# HIGHEST-RISK GROUP: these arms drive tmux directly or launch a real claude process. Every test
# below mocks tmux (and claude, where reached) via setup_mock_bin + BORG_PATH_PREFIX="$MOCK_BIN" —
# borg.zsh resets PATH from scratch at startup and only honors BORG_PATH_PREFIX for prepending, so
# plain `export PATH=...` from a test is silently discarded (see tests/briefing.bats, tests/doctor.bats
# for the established precedent). No test in this section ever leaves tmux/claude/cortex unmocked,
# even on the "clean failure" paths, because the registry-vs-live-tmux reap overlay shells out to
# `tmux has-session` on every registry read regardless of which repository is being asked about — an
# unmocked tmux here would probe (or worse, actually drive) the real developer tmux session.

@test "contract: switch with a query matching exactly one registered repository switches via tmux directly" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    export TMUX_MOCK_HAS_SESSION=1
    # Guard against the interactive work/life boundary prompt (a `read -rk1`) ever firing here
    # regardless of what the host shell happens to export -- this repository name should never be
    # a work repository, but unsetting is cheap insurance against a hung test.
    unset BORG_WORK_PROJECTS
    _mock_tmux

    cat > "$BORG_REGISTRY" <<EOF
{
  "repositories": {
    "demoproj": {
      "path": null,
      "source": "cli",
      "tmux_window": "demoproj",
      "summary": "Working on the thing."
    }
  }
}
EOF

    run_zsh_borg switch demoproj
    [ "$status" -eq 0 ]
    [[ "$output" == *"Switching to demoproj"* ]] || false
    run grep -c "tmux select-window -t borg:demoproj" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}

@test "contract: switch falls through to fzf and returns cleanly when no repository matches" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    _mock_tmux

    # Mock fzf as an Esc/cancel: cmd_switch's `selection=$(... | fzf ...) || return 0` must
    # take the graceful no-op path rather than crashing or hanging on a missing/real fzf.
    # Drain stdin with a timeout, never a bare `cat`: a bare cat on an INHERITED stdin (a caller
    # that ran bats without `< /dev/null`) blocks forever — measured at 44 minutes on 2026-09-18.
    cat > "$MOCK_BIN/fzf" <<'EOF'
#!/usr/bin/env bash
while IFS= read -r -t 1 _; do :; done
exit 1
EOF
    chmod +x "$MOCK_BIN/fzf"

    run_zsh_borg switch no-such-repository-anywhere
    [ "$status" -eq 0 ]
    [[ "$output" != *"Switching to"* ]] || false
}

# cmd_focus is a one-line delegate to cmd_switch (borg.zsh: `cmd_focus() { cmd_switch "${@:-}"; }`).
# The direct-match / tmux-switch behavior is already proven above; this test instead exercises the
# no-live-session path per C4's literal "every arm" requirement, proving dispatch reaches cmd_focus
# (not cmd_switch called some other way) and that it fails cleanly rather than hanging or crashing
# when tmux has no session to switch into.

@test "contract: focus dispatches to switch and fails cleanly with no tmux session available" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    export TMUX_MOCK_HAS_SESSION=0
    unset BORG_WORK_PROJECTS
    _mock_tmux

    cat > "$BORG_REGISTRY" <<EOF
{
  "repositories": {
    "demoproj": {
      "path": null,
      "source": "cli",
      "tmux_window": null,
      "summary": "Working on the thing."
    }
  }
}
EOF

    run_zsh_borg focus demoproj
    [ "$status" -eq 0 ]
    [[ "$output" == *"No tmux window registered for demoproj"* ]] || false
    run grep -c "tmux has-session" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}

# Registry is deliberately left empty: _borg_print_briefing's early-return path
# ("No repositories in registry. Run: borg scan") is the only way to safely exercise cmd_init without
# also needing to mock a `claude -p ...` LLM-briefing call -- a non-empty registry would route
# through that call too. TMUX is set (the direct-exec launch branch) so a real `claude` process is
# never spawned even in principle; only the mocked one on BORG_PATH_PREFIX is reachable.
# TMUX_MOCK_HAS_SESSION=1 also means cmd_init's own `if ! borg_tmux_alive; then tmux new-session -d
# ...` spawn branch is skipped entirely — the mocked "already alive" response prevents even a mocked
# `tmux new-session` invocation, let alone a real one.

@test "contract: init starts a tmux session when none is running and hands off to claude" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    export TMUX_MOCK_HAS_SESSION=1
    _mock_tmux

    export TMUX="/tmp/tmux-mock/default,1234,0"
    export BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/orchestrator-root"
    mkdir -p "$BORG_ORCHESTRATOR_ROOT"

    cat > "$MOCK_BIN/claude" <<EOF
#!/usr/bin/env bash
echo "claude \$*" >> "$TRACE"
exit 0
EOF
    chmod +x "$MOCK_BIN/claude"

    run_zsh_borg init
    [ "$status" -eq 0 ]
    run grep -c "claude --model opus --effort xhigh --name borg-queen --append-system-prompt-file" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}

# THE QUEEN, BY NAME (rename PR R4). With no tmux session running, `borg init` creates the session's first
# window as "queen" (not "orchestrator") and turns automatic-rename off on it; the claude handoff is named
# "borg-queen"; and the launch prompt calls the session the Queen's and says "repository files". The mock
# claude copies its --append-system-prompt-file argument aside because cmd_init deletes the file after
# claude exits. The registry stays empty so no `claude -p` briefing call is reached.
@test "contract: init creates the Queen's window and names the session and prompt for the Queen" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    export TMUX_MOCK_HAS_SESSION=0
    _mock_tmux

    export TMUX="/tmp/tmux-mock/default,1234,0"
    export BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/orchestrator-root"
    mkdir -p "$BORG_ORCHESTRATOR_ROOT"

    cat > "$MOCK_BIN/claude" <<EOF
#!/usr/bin/env bash
echo "claude \$*" >> "$TRACE"
prev=""
for a in "\$@"; do
    [ "\$prev" = "--append-system-prompt-file" ] && cp "\$a" "${BATS_TEST_TMPDIR}/prompt.txt"
    prev="\$a"
done
exit 0
EOF
    chmod +x "$MOCK_BIN/claude"

    run_zsh_borg init
    [ "$status" -eq 0 ]
    run grep -c "tmux new-session -d -s borg -n queen" "$TRACE"
    [ "$output" -ge 1 ]
    run grep -c "tmux set-option -t borg:queen automatic-rename off" "$TRACE"
    [ "$output" -ge 1 ]
    run grep -cE "(-n |borg:|--name borg-)orchestrator" "$TRACE"
    [ "$output" -eq 0 ]
    run grep -c "claude --model opus --effort xhigh --name borg-queen --append-system-prompt-file" "$TRACE"
    [ "$output" -ge 1 ]
    run cat "${BATS_TEST_TMPDIR}/prompt.txt"
    [[ "$output" == *"You are the Queen for this developer's work session."* ]] || false
    [[ "$output" == *"files from this Queen session"* ]] || false
    [[ "$output" == *"Never edit repository"* ]] || false
    [[ "$output" != *"You are the orchestrator"* ]] || false
}


# THE NON-EMPTY-REGISTRY HALF OF THE SAME CALL PATH, and it is new with the 2026-08-27 `--brief`
# fold. The case above deliberately uses an EMPTY registry so it never reaches `claude -p`; that made
# it blind to the one thing the fold changed under `borg init` — `_borg_print_briefing` now builds
# the `borg link` document (a `python3 -m borg_core.link.cli --json` fork at ORCHESTRATOR breadth)
# before it ever prompts. A regression there fails `borg init` at its first step, and every
# assertion in the empty-registry case would stay green.
#
# ONE MOCK, TWO CALLS, DISTINGUISHED BY $1. `cmd_init` invokes `claude` twice: `-p` for the briefing
# narrative and `--name borg-queen ...` for the handoff. The marker rides only on the `-p`
# arm so "the narrative reached stdout" cannot be satisfied by the handoff.
@test "contract: init builds the briefing from the document and still hands off to claude" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    export TMUX_MOCK_HAS_SESSION=1
    _mock_tmux

    export TMUX="/tmp/tmux-mock/default,1234,0"
    export BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/orchestrator-root"
    mkdir -p "$BORG_ORCHESTRATOR_ROOT"

    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle","summary":"Solo.","last_activity":"2026-08-01T10:00:00Z"}}}' \
        > "$BORG_REGISTRY"

    cat > "$MOCK_BIN/claude" <<EOF
#!/usr/bin/env bash
echo "claude \$*" >> "$TRACE"
[ "\$1" = "-p" ] && echo "INIT-NARRATIVE-FROM-MOCKED-CLAUDE"
exit 0
EOF
    chmod +x "$MOCK_BIN/claude"

    run_zsh_borg init
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
    [[ "$output" == *"INIT-NARRATIVE-FROM-MOCKED-CLAUDE"* ]] || false
    # The prompt really was built from a document, not from a registry walk: the briefing dies before
    # `claude -p` if the `--json` build fails, so reaching the marker at all proves the fork worked.
    run grep -c "claude -p" "$TRACE"
    [ "$output" -ge 1 ]
    # And init still completes its actual job.
    run grep -c "claude --model opus --effort xhigh --name borg-queen --append-system-prompt-file" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}


# `borg init` IS THE QUEEN LAUNCHER (decision 4, 2026-10-13): its briefing passes --overview whatever the cwd.
# Without it, `borg init` run from inside a registered repository would brief THAT DIRECTORY ONLY and then
# launch the orchestrator over the whole registry. Asserted on the wire (the python3 argv of the document
# build) AND on the prompt the model is handed (the Queen's breadth, with the other registry entry in it).
#
# MUTATION: change `_borg_print_briefing 0 0 1` in cmd_init back to a bare call and both assertions go red.
@test "contract: init from inside a registered repository still briefs the Queen's overview" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    export PY_TRACE="${BATS_TEST_TMPDIR}/py-trace.log"
    export PROMPT_FILE="${BATS_TEST_TMPDIR}/prompt.txt"
    : > "$TRACE"
    : > "$PY_TRACE"
    export TMUX_MOCK_HAS_SESSION=1
    _mock_tmux

    export TMUX="/tmp/tmux-mock/default,1234,0"
    export BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/orchestrator-root"
    mkdir -p "$BORG_ORCHESTRATOR_ROOT"

    local here="${BATS_TEST_TMPDIR}/ws/here" there="${BATS_TEST_TMPDIR}/ws/there"
    mkdir -p "$here" "$there"
    printf '{"repositories":{"here":{"path":"%s","source":"cli","status":"idle","summary":"Here.","last_activity":"2026-08-01T10:00:00Z"},"there":{"path":"%s","source":"cli","status":"idle","summary":"There.","last_activity":"2026-08-01T10:00:00Z"}}}' \
        "$here" "$there" > "$BORG_REGISTRY"

    local real_python
    real_python=$(command -v python3)
    [ -n "$real_python" ]
    cat > "$MOCK_BIN/python3" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$PY_TRACE"
exec "$real_python" "\$@"
EOF
    chmod +x "$MOCK_BIN/python3"

    cat > "$MOCK_BIN/claude" <<EOF
#!/usr/bin/env bash
echo "claude \$*" >> "$TRACE"
[ "\$1" = "-p" ] && { printf '%s' "\$2" > "$PROMPT_FILE"; echo "INIT-NARRATIVE"; }
exit 0
EOF
    chmod +x "$MOCK_BIN/claude"

    run bash -c "cd '$here' && zsh '$BORG' init"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
    run grep -c -- "borg_core.link.cli --json --overview" "$PY_TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
    run cat "$PROMPT_FILE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"SCOPE: orchestrator"* ]] || false
    [[ "$output" == *"REPOSITORY: here"* ]] || false
    [[ "$output" == *"REPOSITORY: there"* ]] || false
    run grep -c "claude --model opus --effort xhigh --name borg-queen --append-system-prompt-file" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}


# THE TOLERANCE ITSELF, PINNED. `cmd_init` calls `_borg_print_briefing || true`, and until this case
# existed that `|| true` was load-bearing and unmeasured: deleting it left the ENTIRE bats suite
# green, because every other init case supplies a briefing that SUCCEEDS. The 2026-08-27 fold made the
# omission newly dangerous — `_borg_print_briefing` now forks `borg link --json` and returns the
# child's status on a failed BUILD, and borg.zsh's top-of-script `set -e` turns any uncaught non-zero
# into an abort. Without the tolerance a broken document build stops `borg init` before it ever
# reaches the orchestrator session, which is the product; the briefing is only its preamble.
#
# MUTATION, VERIFIED BOTH WAYS: delete `|| true` from `cmd_init`'s `_borg_print_briefing` call and
# this case goes red (init exits 9 and never runs `claude --name borg-queen`); restore it and
# it goes green. Nothing else in the suite moves either way.
#
# THE MOCK IS A PASS-THROUGH ON python3 THAT FAILS ONLY `--json`, the same shape briefing.bats uses
# for "a failed document build names its reason on stderr and exits non-zero". `borg init`'s ONLY
# python3 fork is that build (`borg_desktop_scan` and `_borg_orchestrator_context` are jq), so the
# pass-through is belt-and-braces rather than load-bearing — but it keeps the failure aimed at the
# one rung under test if a future init step forks python3 for something else.
#
# BOTH HALVES ARE LOAD-BEARING. The stderr reason proves the build really failed (an init that
# silently produced a briefing would satisfy the handoff assertion alone), and the handoff assertion
# proves the failure did not stop the session.
@test "contract: init survives a failed document build and still hands off to claude" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    export TMUX_MOCK_HAS_SESSION=1
    _mock_tmux

    export TMUX="/tmp/tmux-mock/default,1234,0"
    export BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/orchestrator-root"
    mkdir -p "$BORG_ORCHESTRATOR_ROOT"

    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle","summary":"Solo.","last_activity":"2026-08-01T10:00:00Z"}}}' \
        > "$BORG_REGISTRY"

    local real_python
    real_python=$(command -v python3)
    [ -n "$real_python" ]
    cat > "$MOCK_BIN/python3" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    if [ "\$a" = "--json" ]; then
        echo "MOCKED-INIT-BUILD-FAILURE" >&2
        exit 9
    fi
done
exec "$real_python" "\$@"
EOF
    chmod +x "$MOCK_BIN/python3"

    cat > "$MOCK_BIN/claude" <<EOF
#!/usr/bin/env bash
echo "claude \$*" >> "$TRACE"
exit 0
EOF
    chmod +x "$MOCK_BIN/claude"

    run_zsh_borg init
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
    # The build really did fail, and said so — `run` merges fd2, so this reads the stderr reason.
    [[ "$output" == *"Could not build the borg link document"* ]] || false
    [[ "$output" == *"MOCKED-INIT-BUILD-FAILURE"* ]] || false
    # The narrative is never reached: the build rung returns before `claude -p`.
    run grep -c "claude -p" "$TRACE"
    [ "$output" -eq 0 ]
    # And init still completes its actual job.
    run grep -c "claude --model opus --effort xhigh --name borg-queen --append-system-prompt-file" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}

@test "contract: claude resumes the orchestrator session via claude --continue when invoked outside tmux" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    unset TMUX
    export BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/orchestrator-root"
    mkdir -p "$BORG_ORCHESTRATOR_ROOT"
    # This branch writes a launcher script to $TMPDIR that a real tmux send-keys would later
    # exec-and-self-delete; the mock just logs the invocation and never runs it, so scope
    # TMPDIR into the sandbox to avoid leaving a stray borg-launch.*.zsh in the real temp dir.
    export TMPDIR="$BATS_TEST_TMPDIR"
    _mock_tmux

    run_zsh_borg claude
    [ "$status" -eq 0 ]
    [[ "$output" == *"Resuming the Queen"* ]] || false
    run grep -c "tmux send-keys" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
    run grep -c "tmux attach-session -t borg" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}

# Formerly pinned a known bug: _borg_launch_in_tmux returned the status of its cleanup `[[ ]]` test
# (1 when cmd_claude had no prompt file) instead of claude's. Fixed; this now pins exit 0.
@test "contract: claude reaches and execs claude --continue when already inside tmux" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"
    export TMUX="/tmp/tmux-mock/default,1234,0"
    export BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/orchestrator-root"
    mkdir -p "$BORG_ORCHESTRATOR_ROOT"

    cat > "$MOCK_BIN/claude" <<EOF
#!/usr/bin/env bash
echo "claude \$*" >> "$TRACE"
exit 0
EOF
    chmod +x "$MOCK_BIN/claude"

    run_zsh_borg claude
    [ "$status" -eq 0 ]
    [[ "$output" == *"Resuming the Queen"* ]] || false
    run grep -c "claude --model opus --effort xhigh --continue" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]
}

@test "contract: cortex-resume fails cleanly with no pending wakes state file" {
    run_zsh_borg cortex-resume
    [ "$status" -ne 0 ]
    [[ "$output" == *"no pending cortex wakes"* ]] || false
}

@test "contract: cortex-resume wakes the matching pane and drops the entry" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/trace.log"
    : > "$TRACE"

    # list-panes -t %42 (existence probe) succeeds -> cmd_cortex_resume skips its
    # re-resolve-a-stale-pane-id fallback path and sends straight to %42.
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
echo "tmux $*" >> "$TRACE"
case "$1" in
    list-panes) exit 0 ;;
    send-keys)  exit 0 ;;
    *)          exit 0 ;;
esac
EOF
    chmod +x "$MOCK_BIN/tmux"

    cat > "$BORG_DIR/cortex-wakes.json" <<'EOF'
{
  "wakes": [
    {
      "pane_id": "%42",
      "project": "demoproj",
      "session": "borg",
      "window": "demoproj",
      "pane_index": "0"
    }
  ]
}
EOF

    run_zsh_borg cortex-resume demoproj
    [ "$status" -eq 0 ]
    [[ "$output" == *"sent 'wake up!' to demoproj"* ]] || false
    run grep -c "tmux send-keys -t %42 wake up! Enter" "$TRACE"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]

    # AC4: the pre-move config-dir file was READ; the pruned copy was WRITTEN to the state root. The
    # old file is left alone (still lists demoproj), the new one exists and no longer does.
    [ -f "$XDG_STATE_HOME/borg/cortex-wakes.json" ]
    run grep -c "demoproj" "$XDG_STATE_HOME/borg/cortex-wakes.json"
    [ "$status" -ne 0 ]
    run grep -c "demoproj" "$BORG_DIR/cortex-wakes.json"
    [ "$status" -eq 0 ]
}

# ── lifecycle / destructive-adjacent: sever(down), regenerate(tidy), setup, store-secret, ────────
# ── start ──────────────────────────────────────────────────────────────────────────────────────

# cmd_down tears down every borg tmux window + the tmux session itself, and can shell out to
# `drone down` / `docker compose down` / the shared stillpoint Supabase stack. Per CRITICAL SAFETY
# RULE #1/#2 this must never touch a REAL tmux server or docker daemon, regardless of what's actually
# running on the host at test time (e.g. a live "borg" tmux session on Noah's own machine). tmux,
# docker, and drone are all mocked via BORG_PATH_PREFIX — borg.zsh resets $PATH from scratch at
# startup, so a plain PATH export from the test would be silently discarded and a real tmux/docker
# elsewhere on $PATH would win.
#
# The mock tmux reports one alive session with one window that has no @project_dir option set, which
# routes cmd_down through its simpler "no repository dir" branch (a direct tmux kill-window, skipping
# the interactive /borg-link-up checkpoint offer entirely — that path is exercised by unit-level
# coverage elsewhere, not needed again here). This proves the real teardown sequence (has-session ->
# list-windows -> per-window kill-window -> kill-session, plus the shared-Supabase docker inspect)
# actually fires against the real dispatch layer, entirely against mocks.
# Mock tmux/docker/drone that RECORD every call (one file per binary) and report a live session, so
# a teardown that fires is visible in the trace. Interception is checked by resolving each binary.
_mock_teardown_infra() {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export BORG_TMUX_SESSION="borg"

    cat > "$MOCK_BIN/tmux" <<EOF
#!/usr/bin/env bash
echo "\$@" >> "$MOCK_BIN/tmux.calls"
case "\$1" in
    has-session) exit 0 ;;
    list-windows) printf '%s\n' \${TMUX_TEARDOWN_WINDOWS:-testproj} ;;
    show-option) exit 1 ;;
esac
exit 0
EOF
    chmod +x "$MOCK_BIN/tmux"

    cat > "$MOCK_BIN/docker" <<EOF
#!/usr/bin/env bash
echo "\$@" >> "$MOCK_BIN/docker.calls"
if [[ "\$1" == "inspect" ]]; then
    echo "false"
fi
exit 0
EOF
    chmod +x "$MOCK_BIN/docker"

    cat > "$MOCK_BIN/drone" <<EOF
#!/usr/bin/env bash
echo "\$@" >> "$MOCK_BIN/drone.calls"
exit 0
EOF
    chmod +x "$MOCK_BIN/drone"

    local bin resolved
    for bin in tmux docker drone; do
        resolved=$(PATH="$MOCK_BIN:/usr/bin:/bin" command -v "$bin")
        [ "$resolved" = "$MOCK_BIN/$bin" ]
    done
}

@test "contract: down tears down mocked tmux/docker without touching real infrastructure" {
    _mock_teardown_infra

    run_zsh_borg down

    [ "$status" -eq 0 ]
    local calls
    calls=$(cat "$MOCK_BIN/tmux.calls")
    [[ "$calls" == *"has-session -t borg"* ]] || false
    [[ "$calls" == *"kill-window -t borg:testproj"* ]] || false
    [[ "$calls" == *"kill-session -t borg"* ]] || false
}

# THE QUEEN'S WINDOW IS SKIPPED UNDER BOTH ITS NAMES. `borg init` now creates the window as "queen", but a
# session started before the rename keeps its "orchestrator" window until Noah renames it, so cmd_down must
# treat either name as the Queen's (no @project_dir lookup, no kill-window; kill-session reaps it). The
# repository window in the same list is still torn down, so the skip is not "nothing was listed".
# MUTATION THAT TURNS THIS RED: drop `"$wname" == "orchestrator"` (or the "queen" arm) from cmd_down's skip list.
@test "contract: down skips the Queen's window under both the old and the new name" {
    _mock_teardown_infra
    export TMUX_TEARDOWN_WINDOWS="queen orchestrator testproj"

    run_zsh_borg down

    [ "$status" -eq 0 ]
    local calls
    calls=$(cat "$MOCK_BIN/tmux.calls")
    [[ "$calls" == *"kill-window -t borg:testproj"* ]] || false
    [[ "$calls" != *"kill-window -t borg:queen"* ]] || false
    [[ "$calls" != *"kill-window -t borg:orchestrator"* ]] || false
    [[ "$calls" != *"show-option -t borg:queen"* ]] || false
    [[ "$calls" != *"show-option -t borg:orchestrator"* ]] || false
}

@test "contract: help names the Queen on the init and claude lines" {
    run_zsh_borg help
    [ "$status" -eq 0 ]
    [[ "$output" == *"    init                Launch the Queen: morning briefing + Claude session"* ]] || false
    [[ "$output" == *"    claude              Resume the Queen session (continue most recent)"* ]] || false
    [[ "$output" != *"Launch orchestrator"* ]] || false
}

@test "contract: sever with an argument refuses, points at git mv, and tears nothing down" {
    _mock_teardown_infra

    run_zsh_borg sever some-slug

    [ "$status" -ne 0 ]
    [[ "$output" == *"borg down"* ]] || false
    [[ "$output" == *"git mv docs/plans/directives/<slug>.md docs/plans/severed/"* ]] || false
    [ ! -e "$MOCK_BIN/tmux.calls" ]
    [ ! -e "$MOCK_BIN/docker.calls" ]
    [ ! -e "$MOCK_BIN/drone.calls" ]
}

@test "contract: bare sever also refuses and tears nothing down" {
    _mock_teardown_infra

    run_zsh_borg sever

    [ "$status" -ne 0 ]
    [[ "$output" == *"git mv docs/plans/directives/<slug>.md docs/plans/severed/"* ]] || false
    [ ! -e "$MOCK_BIN/tmux.calls" ]
    [ ! -e "$MOCK_BIN/docker.calls" ]
    [ ! -e "$MOCK_BIN/drone.calls" ]
}

@test "contract: help lists down, not sever, and never says sever retires a directive" {
    run_zsh_borg help

    [ "$status" -eq 0 ]
    [[ "$output" == *"down                Tear down everything"* ]] || false
    [[ "$output" != *"    sever               "* ]] || false
    [[ "$output" != *"Retire/archive"* ]] || false
    [[ "$output" == *"never retired a directive"* ]] || false
}

# cmd_tidy archives repositories idle >48h, but only after a `read -rk1` "Archive all? [y/N]"
# confirmation. zsh's `-k1` (single-keypress) read requires a real controlling terminal — under
# bats' non-interactive stdin it fails immediately, and because borg.zsh runs under `set -e`, the
# whole invocation dies right there. That makes the "stale repository found" path safe to run for real
# against a sandboxed registry fixture: detection happens (proving the stale-scan logic and dispatch
# both work), but there is no reachable path in this suite to a real archive write.

@test "contract: regenerate reports no stale repositories on a fresh, empty registry" {
    echo '{"repositories":{}}' > "$BORG_REGISTRY"

    run_zsh_borg regenerate

    [ "$status" -eq 0 ]
    [[ "$output" == *"No stale repositories"* ]] || false
}

@test "contract: regenerate finds a stale repository and fails cleanly (non-interactive) without archiving it" {
    printf '{"repositories":{"stale-proj":{"path":"/tmp/stale-proj","status":"idle","last_activity":"2020-01-01T00:00:00Z"}}}' \
        > "$BORG_REGISTRY"

    run_zsh_borg regenerate < /dev/null

    [ "$status" -ne 0 ]
    [[ "$output" == *"Stale repositories"* ]] || false
    [[ "$output" == *"stale-proj"* ]] || false

    local registry_after
    registry_after=$(cat "$BORG_REGISTRY")
    [[ "$registry_after" != *"archived"* ]] || false
}

# cmd_setup is a first-run installer wizard: past its first prompt it can run a real dotfiles
# installer (a bash script from $BORG_HOME/dotfiles), offer `brew install`, register hooks with a
# real `cortex` CLI, chmod the real repo's own hooks/*.sh in place, and unconditionally shells out to
# scripts/build-plugin.sh — none of which are safe to actually let run here (CRITICAL SAFETY RULE
# #1/#2), and it takes no arguments and has no --dry-run flag to short-circuit into.
#
# `read -r _reply` at the very first wizard prompt ("Set up starter dotfiles?") returns nonzero on
# EOF, and because borg.zsh runs under `set -e`, the whole invocation dies right there — before the
# `if` that would even reference the dotfiles source, and long before hooks/skills/build-plugin are
# ever touched. That makes "run non-interactively" a genuinely safe, real contract test (same shape
# as the store-secret non-tty test below), not a dispatch-only fallback: confirmed by asserting no
# hooks/ or skills/ directory is created under the sandboxed $HOME/.claude afterward.
#
# HONEST GAP (from the drafting group, preserved): a full, faithfully-mocked end-to-end execution of
# cmd_setup (overriding BORG_HOME to a fixture dir, mocking cortex/tmux/fzf/nvim/brew) was
# investigated and rejected — with the default BORG_HOME (the real repo), cmd_setup runs
# `chmod +x "$BORG_HOME/hooks/"*.sh` unconditionally early in its hooks-install step, which mutates
# file mode bits on the REAL repo's own hook scripts (idempotent, but still a real filesystem touch
# outside BATS_TEST_TMPDIR). A fully safe alternative would need a from-scratch fixture mirroring
# lib/*.zsh, lib/*.sh, hooks/*.sh, skills/*, agents/*.md — more engineering/risk than this pass calls
# for. The hooks/skills/plugin-build install machinery inside cmd_setup remains untested beyond this
# safe non-interactive die path.
@test "contract: setup dispatches to cmd_setup and dies cleanly, non-interactively, before any install step" {
    run_zsh_borg setup < /dev/null

    [ "$status" -ne 0 ]
    [[ "$output" == *"Set up starter dotfiles?"* ]] || false
    [[ "$output" != *"unknown command"* ]] || false
    [ ! -d "$BORG_TEST_HOME/.claude/hooks" ]
    [ ! -d "$BORG_TEST_HOME/.claude/skills" ]
}

# cmd_store_secret writes to the real macOS Keychain via `security` — never safe to actually invoke
# (CRITICAL SAFETY RULE #2). It hard-requires an interactive terminal on stdin
# (`[[ -t 0 ]] || die ...`), checked immediately after arg validation and well before it ever touches
# `security`. bats' own invocation is exactly the non-interactive case this guards against, so this is
# a real, honest, safe contract test rather than something needing exotic mocking.

@test "contract: store-secret without a name errors on usage before touching the keychain" {
    run_zsh_borg store-secret

    [ "$status" -ne 0 ]
    [[ "$output" == *"usage: borg store-secret"* ]] || false
}

@test "contract: store-secret refuses to run non-interactively, before touching the keychain" {
    run_zsh_borg store-secret SOME_TEST_KEY < /dev/null

    [ "$status" -ne 0 ]
    [[ "$output" == *"interactive terminal"* ]] || false
}

# cmd_start links PROJECT_PLAN.md to docs/plans/directives/<slug>.md (#538): the plan is never tracked, so the
# directive stays where it is and an untracked relative symlink points at it. Tested against a fresh,
# throwaway git-initialized temp repo under BATS_TEST_TMPDIR, with the cd inside a disposable `bash -c`.

@test "contract: start links PROJECT_PLAN.md to the directive and excludes it" {
    local repo="${BATS_TEST_TMPDIR}/start_repo"
    mkdir -p "$repo/docs/plans/directives"
    git -C "$repo" init -q
    printf '# My Directive\n\nTest content.\n' > "$repo/docs/plans/directives/my-directive.md"
    git -C "$repo" add docs/plans/directives/my-directive.md
    git -C "$repo" -c user.email=test@example.com -c user.name=test commit -q -m "add directive"

    run bash -c "cd '$repo' && zsh '$BORG' start my-directive"

    [ "$status" -eq 0 ]
    [[ "$output" == *"in-flight: PROJECT_PLAN.md"* ]] || false
    [ -L "$repo/PROJECT_PLAN.md" ]
    [ "$(readlink "$repo/PROJECT_PLAN.md")" = "docs/plans/directives/my-directive.md" ]
    [ -f "$repo/docs/plans/directives/my-directive.md" ]
    [ -z "$(git -C "$repo" status --porcelain)" ]
    git -C "$repo" check-ignore -q PROJECT_PLAN.md

    run bash -c "cd '$repo' && zsh '$BORG' start my-directive"
    [ "$status" -eq 0 ]
    [ "$(grep -cxF /PROJECT_PLAN.md "$repo/.git/info/exclude")" -eq 1 ]
}

@test "contract: start refuses when a different plan is already in flight" {
    local repo="${BATS_TEST_TMPDIR}/start_repo_busy"
    mkdir -p "$repo/docs/plans/directives"
    git -C "$repo" init -q
    printf '# A\n' > "$repo/docs/plans/directives/a.md"
    printf '# B\n' > "$repo/docs/plans/directives/b.md"
    ln -s docs/plans/directives/a.md "$repo/PROJECT_PLAN.md"

    run bash -c "cd '$repo' && zsh '$BORG' start b"

    [ "$status" -ne 0 ]
    [[ "$output" == *"already in-flight"* ]] || false
    [ "$(readlink "$repo/PROJECT_PLAN.md")" = "docs/plans/directives/a.md" ]
}

@test "contract: start replaces a dangling PROJECT_PLAN.md link and says so (#538)" {
    local repo="${BATS_TEST_TMPDIR}/start_repo_dangling"
    mkdir -p "$repo/docs/plans/directives"
    git -C "$repo" init -q
    printf '# B\n' > "$repo/docs/plans/directives/b.md"
    ln -s docs/plans/directives/gone.md "$repo/PROJECT_PLAN.md"

    run bash -c "cd '$repo' && zsh '$BORG' start b"

    [ "$status" -eq 0 ]
    [[ "$output" == *"replacing dangling PROJECT_PLAN.md -> docs/plans/directives/gone.md"* ]] || false
    [ "$(readlink "$repo/PROJECT_PLAN.md")" = "docs/plans/directives/b.md" ]
    [ -e "$repo/PROJECT_PLAN.md" ]
}

@test "contract: start replaces a link into docs/plans/assimilated as a finished plan (#538)" {
    local repo="${BATS_TEST_TMPDIR}/start_repo_assimilated"
    mkdir -p "$repo/docs/plans/directives" "$repo/docs/plans/assimilated"
    git -C "$repo" init -q
    printf '# Done\n' > "$repo/docs/plans/assimilated/done.md"
    printf '# Next\n' > "$repo/docs/plans/directives/next.md"
    ln -s docs/plans/assimilated/done.md "$repo/PROJECT_PLAN.md"

    run bash -c "cd '$repo' && zsh '$BORG' start next"

    [ "$status" -eq 0 ]
    [[ "$output" == *"replacing finished plan link -> docs/plans/assimilated/done.md"* ]] || false
    [ "$(readlink "$repo/PROJECT_PLAN.md")" = "docs/plans/directives/next.md" ]
}

# `borg start` asks the resolver (lib/plan-resolve.sh) what an existing link means, so it agrees with every reader
# whatever the spelling: absolute and ./ links into assimilated/ are finished, and ./ or absolute links to the same
# directive are already linked.
_start_repo_with_link() {
    local name="$1" link_target="$2"
    local repo="${BATS_TEST_TMPDIR}/${name}"
    mkdir -p "$repo/docs/plans/directives" "$repo/docs/plans/assimilated"
    git -C "$repo" init -q
    printf '# Done\n' > "$repo/docs/plans/assimilated/done.md"
    printf '# Next\n' > "$repo/docs/plans/directives/next.md"
    printf '# Other\n' > "$repo/docs/plans/directives/other.md"
    ln -s "${link_target//@REPO@/$repo}" "$repo/PROJECT_PLAN.md"
    printf '%s' "$repo"
}

@test "contract: start replaces an ABSOLUTE link into docs/plans/assimilated as finished (#551)" {
    local repo
    repo=$(_start_repo_with_link start_abs_done "@REPO@/docs/plans/assimilated/done.md")

    run bash -c "cd '$repo' && zsh '$BORG' start next"

    [ "$status" -eq 0 ]
    [[ "$output" == *"replacing finished plan link"* ]] || false
    [ "$(readlink "$repo/PROJECT_PLAN.md")" = "docs/plans/directives/next.md" ]
}

@test "contract: start replaces a ./ link into docs/plans/assimilated as finished (#551)" {
    local repo
    repo=$(_start_repo_with_link start_dot_done "./docs/plans/assimilated/done.md")

    run bash -c "cd '$repo' && zsh '$BORG' start next"

    [ "$status" -eq 0 ]
    [[ "$output" == *"replacing finished plan link"* ]] || false
    [ "$(readlink "$repo/PROJECT_PLAN.md")" = "docs/plans/directives/next.md" ]
}

@test "contract: start is a no-op when a ./ link already points at the directive (#551)" {
    local repo
    repo=$(_start_repo_with_link start_dot_same "./docs/plans/directives/next.md")

    run bash -c "cd '$repo' && zsh '$BORG' start next"

    [ "$status" -eq 0 ]
    [[ "$output" != *"already in-flight"* ]] || false
    [ "$(readlink "$repo/PROJECT_PLAN.md")" = "./docs/plans/directives/next.md" ]
}

@test "contract: start is a no-op when an absolute link already points at the directive (#551)" {
    local repo
    repo=$(_start_repo_with_link start_abs_same "@REPO@/docs/plans/directives/next.md")

    run bash -c "cd '$repo' && zsh '$BORG' start next"

    [ "$status" -eq 0 ]
    [[ "$output" != *"already in-flight"* ]] || false
    [ "$(readlink "$repo/PROJECT_PLAN.md")" = "${repo}/docs/plans/directives/next.md" ]
}

@test "contract: start still refuses an absolute link to a different in-flight directive (#551)" {
    local repo
    repo=$(_start_repo_with_link start_abs_other "@REPO@/docs/plans/directives/other.md")

    run bash -c "cd '$repo' && zsh '$BORG' start next"

    [ "$status" -ne 0 ]
    [[ "$output" == *"already in-flight"* ]] || false
    [ "$(readlink "$repo/PROJECT_PLAN.md")" = "${repo}/docs/plans/directives/other.md" ]
}

@test "contract: _borg_read_directives leaves the in-flight directive out of the pending list (#538)" {
    local repo="${BATS_TEST_TMPDIR}/read_dirs_repo"
    mkdir -p "$repo/docs/plans/directives"
    printf '# Flying\n' > "$repo/docs/plans/directives/flying.md"
    printf '# Waiting\n' > "$repo/docs/plans/directives/waiting.md"

    run zsh -c "set -- help; source '$BORG' >/dev/null 2>&1; _borg_read_directives '$repo'"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "2" ]

    ln -s docs/plans/directives/flying.md "$repo/PROJECT_PLAN.md"
    run zsh -c "set -- help; source '$BORG' >/dev/null 2>&1; _borg_read_directives '$repo'"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "1" ]
    [[ "$output" == *"waiting"* ]] || false
    [[ "$output" != *"flying"* ]] || false
}

@test "contract: start keeps a user's last exclude line intact when the file has no trailing newline (#551)" {
    local repo="${BATS_TEST_TMPDIR}/start_repo_nonl"
    mkdir -p "$repo/docs/plans/directives"
    git -C "$repo" init -q
    printf '# A\n' > "$repo/docs/plans/directives/a.md"
    mkdir -p "$repo/.git/info"
    printf '*.swp' > "$repo/.git/info/exclude"

    run bash -c "cd '$repo' && zsh '$BORG' start a"

    [ "$status" -eq 0 ]
    [ "$(grep -cxF '*.swp' "$repo/.git/info/exclude")" -eq 1 ]
    [ "$(grep -cxF /PROJECT_PLAN.md "$repo/.git/info/exclude")" -eq 1 ]
    git -C "$repo" check-ignore -q PROJECT_PLAN.md

    run bash -c "cd '$repo' && zsh '$BORG' start a"
    [ "$status" -eq 0 ]
    [ "$(grep -cxF /PROJECT_PLAN.md "$repo/.git/info/exclude")" -eq 1 ]
}

@test "contract: start fails and prints no in-flight line when the link cannot be made (#551)" {
    [ "$(id -u)" -ne 0 ] || skip "root ignores directory permissions"
    local repo="${BATS_TEST_TMPDIR}/start_repo_ro"
    mkdir -p "$repo/docs/plans/directives"
    git -C "$repo" init -q
    printf '# A\n' > "$repo/docs/plans/directives/a.md"
    chmod a-w "$repo"

    # Called under `||`, where errexit is suspended: the failure must come from cmd_start's own status check,
    # not from the top-level `set -e` that happens to kill the CLI process.
    run zsh -c "set -- help; source '$BORG' >/dev/null 2>&1; cd '$repo' && { cmd_start a && echo RC=0 || echo RC=\$?; }"
    chmod u+w "$repo"

    [[ "$output" == *"RC=1"* ]] || false
    [[ "$output" == *"$repo/PROJECT_PLAN.md"* ]] || false
    [[ "$output" != *"in-flight: PROJECT_PLAN.md"* ]] || false
    [ ! -e "$repo/PROJECT_PLAN.md" ]
}

@test "contract: start errors cleanly on a directive slug that does not exist" {
    local repo="${BATS_TEST_TMPDIR}/start_repo_missing"
    mkdir -p "$repo/docs/plans/directives"
    git -C "$repo" init -q

    run bash -c "cd '$repo' && zsh '$BORG' start no-such-directive"

    [ "$status" -ne 0 ]
    [[ "$output" == *"no such directive"* ]] || false
    [ ! -f "$repo/PROJECT_PLAN.md" ]
}

# ══════════════════════════════════════════════════════════════════════════════
# `borg link` PARITY HARNESS — Phase 0 of the Python-core port (PROJECT_PLAN A1)
#
# WHY THIS EXISTS. `borg link` is moving out of zsh into borg_core/link/ with human-readable output
# unchanged. A port needs contract tests written against TODAY's zsh that pass *unchanged* on
# Python — an edited assertion is not a parity proof (A4). Everything below is therefore written
# against the zsh implementation on `main` and must be green BEFORE any port work starts.
#
# HOW PARITY IS ASSERTED. The three primary renderers (--porcelain, overview, deep dive) are pinned
# with golden files under tests/fixtures/link/ and compared with `diff` on EXACT bytes — ANSI escape
# sequences, column padding and blank lines included. Substring assertions would pass against a
# renderer that quietly changed padding or dropped a color, which is precisely the drift this port
# can produce. Branch behavior that is time-, environment-, or exit-code-dependent is asserted
# directly instead, because a golden cannot express it.
#
# THE ONE NORMALIZATION. `$BATS_TEST_TMPDIR` is a fresh random path per run, and the deep dive
# prints the repository's path. It is rewritten to `<TMP>` before the diff; nothing else is touched.
#
# DETERMINISM RULES followed by every fixture here:
#   - tmux is ALWAYS mocked. borg_reap_overlay shells out to the real tmux on every registry read,
#     so an unmocked `active` fixture is silently downgraded to `idle` (and probes the developer's
#     real session — CRITICAL SAFETY RULE #2).
#   - Modes that print a RAW timestamp (--porcelain, deep dive) use fixed ISO dates. The overview
#     prints a RELATIVE time, so its fixture timestamps are computed at run time and land in stable
#     buckets ("2h ago", "yesterday", "5d ago").
#   - The deep dive's summary is kept under 70 chars so `fold -s -w 70` is a no-op; this leaves the
#     wrap path itself unexercised by this golden (a known weakness, not a strength) — see the wrap
#     assertion comment at ~:2030 for why wrap output is pinned structurally rather than byte-exact.
#
# REGENERATING GOLDENS: `BORG_UPDATE_GOLDEN=1 bats tests/cli_contract.bats`. Regeneration is
# legitimate only when the output change is the deliberate, intended result of a change you made —
# review the resulting diff line by line. Never regenerate to make a failure disappear.
# ══════════════════════════════════════════════════════════════════════════════

LINK_GOLDEN_DIR="${BATS_TEST_DIRNAME}/fixtures/link"

# ISO-8601 UTC timestamp `$1` seconds in the past, computed at RUN time so the overview's relative
# -time column is stable in a golden. BSD takes an epoch via `-r`; GNU's `-r` means "reference file"
# and fails, falling through to `-d @epoch`. Same split as _borg_file_mtime / _borg_reverse_lines.
_link_iso_ago() {
    local secs="$1" now epoch
    now=$(date -u +%s)
    epoch=$((now - secs))
    date -u -r "$epoch" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
        || date -u -d "@$epoch" +"%Y-%m-%dT%H:%M:%SZ"
}

# Mock tmux so each repository named in $1 (one per LINE) reads as a live window. Since derive-dont-store S1
# a window no longer makes a row live (a `claude` pane in its directory does: TMUX_MOCK_PANES, which
# _link_seed_checkpoints fills). TRACE must be exported before _mock_tmux's script runs: its `>> "$TRACE"` would
# otherwise fail to open and leak a shell error onto stderr, which the golden diff would catch as a
# spurious mismatch (same redirect-open-order trap documented in hooks/CLAUDE.md).
_link_mock_tmux() {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/tmux-trace.log"
    : > "$TRACE"
    export TMUX_MOCK_HAS_SESSION=1
    export TMUX_MOCK_WINDOWS="$1"
    _mock_tmux
}

# Byte-compare a `borg link` invocation against tests/fixtures/link/<name>.golden.
#
# WHAT KEEPS THESE REPRODUCIBLE NOW THAT `link` SWEEPS (B7). Two things, and only two:
#   1. setup_temp_dirs points BORG_RECON_ADAPTER_PATH at an empty directory, so zero adapters are
#      discovered, no `since` is resolved and no subprocess runs. Without it these four goldens
#      would byte-capture whatever GitHub returned that minute — and `BORG_UPDATE_GOLDEN=1` would
#      freeze one machine's network state as the oracle.
#   2. render.py does not print any part of `grid`. The sweep lands in the DOCUMENT only, so the
#      human output these goldens capture is byte-identical to what it was pre-S3.
#
# AC2 LANDED AND (2) IS NOW FALSE — render.document prints the grid. These four goldens keep working
# on (1) ALONE, and deliberately so: none of their fixture registries carries a `.borg/programs`
# directory, so `selected_refs` is empty, `start_fetch` returns before forking, and the only
# sweep-derived text in them is the deterministic
# `sweep: no recon adapters found on <TMP>/no-adapters` warning. That warning is the LIVE TRIPWIRE
# for setup_temp_dirs' adapter neutralization, which is why the sweep fixture is NOT exported
# globally here: doing so would replace it with a "replayed from fixture" line in every link test and
# delete the only thing that notices if adapter discovery starts finding the developer's real
# adapters. The manifest-bearing goldens have their own helper, `_assert_link_grid_golden`, which
# exports both seams.
#
# THE SCRUB HAS THREE EXPRESSIONS, not one. `$BATS_TEST_TMPDIR` is a fresh random path per run and the
# IN FOCUS card prints the repository's path; `$BATS_TEST_DIRNAME` is this checkout's `tests/` directory
# and reaches the page through the fixture-replay warnings, which name their fixture by ABSOLUTE
# path. With only the first expression the grid goldens would be green on the authoring machine and
# red everywhere else — the class of bug that is invisible precisely where it is being tested.
#
# The third normalizes the IN FOCUS card's RAW `Last active:` value, and it is addressed to that ONE
# LINE rather than applied globally: `--porcelain` emits raw timestamps as its actual contract and
# its golden must keep pinning them byte for byte. See `_link_registry_deep` for why a fixed fixture
# date stopped being the deterministic choice the moment one page carried both the raw form and the
# board's relative one.
# A CUT DEPENDS ON THE LENGTH OF WHAT IS CUT, AND A GOLDEN MAY NOT (doorways S2). The Queen's page is fitted to 100
# columns, and the warnings under SIGNALS name a fixture or an adapter directory by ABSOLUTE path: a long path puts the
# cut INSIDE it, after which no scrub can find it, and the cut lands somewhere else on a machine with a shorter
# `$TMPDIR` or a checkout in a different place. So the golden runs read their seams from a scratch directory whose path
# has the same length everywhere (`/tmp/bg.XXXXXX`, 14 characters on macOS and Linux alike), copied there with the
# fixtures they need, and `<TMP>` is substituted for it AFTER the cut. A failing cut is then the same cut on every
# machine, and the golden pins the page a reader sees, not the page a wide terminal would.
_link_golden_alias() {
    case " $* " in *" --full "*) return 0 ;; esac
    [ -n "${LINK_ALIAS:-}" ] || LINK_ALIAS="$(mktemp -d /tmp/bg.XXXXXX)"
    mkdir -p "${LINK_ALIAS}/no-adapters"
    export BORG_RECON_ADAPTER_PATH="${LINK_ALIAS}/no-adapters"
    local seam
    for seam in BORG_LINK_FETCH_FIXTURE BORG_LINK_SWEEP_FIXTURE; do
        [ -n "${!seam:-}" ] || continue
        [[ "${!seam}" == "${LINK_ALIAS}/"* ]] || cp "${!seam}" "${LINK_ALIAS}/${!seam##*/}"
        export "${seam}=${LINK_ALIAS}/${!seam##*/}"
    done
}

teardown() {
    [ -z "${LINK_ALIAS:-}" ] || rm -rf -- "${LINK_ALIAS}"
}

_assert_link_golden() {
    local name="$1"; shift
    local raw="${BATS_TEST_TMPDIR}/${name}.raw" actual="${BATS_TEST_TMPDIR}/${name}.actual"
    _link_golden_alias "$@"
    # The map is pinned to a directory that does not exist, so IN FOCUS prints the one `no map at <TMP>/map` line:
    # the compass renders on every page, and the sandbox's default ($HOME/dev/map) would put a `/home/` path in
    # the golden, which the no-absolute-path check below rightly refuses.
    BORG_MAP_DIR="${LINK_ALIAS:-${BATS_TEST_TMPDIR}}/map" zsh "$BORG" "$@" > "$raw" 2>&1
    sed -e "s|${LINK_ALIAS:-@@none@@}|<TMP>|g" \
        -e "s|${BATS_TEST_TMPDIR}|<TMP>|g" \
        -e "s|${BATS_TEST_DIRNAME}|<TESTS>|g" \
        -e '/Last active:/ s|[0-9-]\{10\}T[0-9:]\{8\}Z|<TS>|g' "$raw" > "$actual"

    if [ -n "${BORG_UPDATE_GOLDEN:-}" ]; then
        mkdir -p "$LINK_GOLDEN_DIR"
        cp "$actual" "${LINK_GOLDEN_DIR}/${name}.golden"
    fi

    [ -f "${LINK_GOLDEN_DIR}/${name}.golden" ] || {
        echo "missing golden: ${name}.golden (regenerate with BORG_UPDATE_GOLDEN=1)" >&2
        false
    }
    run diff -u "${LINK_GOLDEN_DIR}/${name}.golden" "$actual"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
}

# ── fixtures ─────────────────────────────────────────────────────────────────

# `borg link` takes a repository's summary from its latest CHECKPOINT FILE and never from the registry's
# `summary` (the transcript heuristic's output). A fixture that put the string in the registry would
# supply the value production must derive, which proves nothing -- so this rewrites the fixture the
# registry above just wrote: every repository's `summary` becomes a real `**tl;dr** -- ...` checkpoint at
# <path>/.borg/checkpoints/, and the registry key is DELETED so a reader that still consulted it would
# render nothing. A repository with a null path is given a directory under cpws/ to hold its checkpoint.
#
# THE SAME HOLDS FOR STATUS AND LAST ACTIVITY since derive-dont-store S1 (borg_core/link/facts.py derives both at
# read time). The checkpoint is NAMED by the row's `last_activity` (its local-time stamp, the way a real one is
# named), so it owns the time as well as the summary, and the key is DELETED too: a reader that still consulted
# it would render "never". A row with a summary and no `last_activity` gets an automatic checkpoint (the PreCompact
# marker), which states a summary and no time, so it still reads "never". Every `waiting` or `active` row with a
# path gets a live `claude` pane in its directory (TMUX_MOCK_PANES, the `list-panes -a` arm of _mock_tmux), which
# is what keeps its hook word; an idle row gets none. The pane list is rebuilt from the whole registry each call.
_link_seed_checkpoints() {
    local name dir when stamp
    jq -r '.repositories | to_entries[]
        | select((.value.summary | type == "string") or (.value.last_activity | type == "string")) | .key' \
        "$BORG_REGISTRY" | while read -r name; do
            dir=$(jq -r --arg n "$name" '.repositories[$n].path // empty' "$BORG_REGISTRY")
            # A cpws/ directory is this helper's own, and one test can seed two fixtures that share a name
            # (the four-goldens gate runs porcelain, then overview): start it empty, or the first fixture's
            # dated checkpoint would own the second one's time.
            [ -n "$dir" ] || { dir="${BATS_TEST_TMPDIR}/cpws/$name"; rm -rf -- "$dir"; }
            when=$(jq -r --arg n "$name" '.repositories[$n].last_activity // empty' "$BORG_REGISTRY")
            stamp="2026-08-01-0900"
            [ -z "$when" ] || stamp=$(jq -rn --arg t "$when" '$t | fromdateiso8601 | localtime | strftime("%Y-%m-%d-%H%M%S")')
            mkdir -p "$dir/.borg/checkpoints"
            {
                if jq -e --arg n "$name" '.repositories[$n].summary | type == "string"' "$BORG_REGISTRY" >/dev/null; then
                    printf '**tl;dr** — '
                    jq -j --arg n "$name" '.repositories[$n].summary' "$BORG_REGISTRY"
                    printf '\n\n'
                fi
                printf '## 1. Goal\n\nSeeded by the fixture.\n'
                [ -n "$when" ] || printf '\n<!-- borg:auto-checkpoint seeded by the fixture: a summary, no time -->\n'
            } > "$dir/.borg/checkpoints/${stamp}.md"
            jq --arg n "$name" --arg d "$dir" \
                '.repositories[$n] |= (del(.summary, .last_activity) | .path = $d)' "$BORG_REGISTRY" \
                > "$BORG_REGISTRY.tmp" && mv "$BORG_REGISTRY.tmp" "$BORG_REGISTRY"
        done
    TMUX_MOCK_PANES=$(jq -r '.repositories[] | select(type == "object")
        | select((.status == "waiting" or .status == "active") and (.path | type == "string"))
        | "claude\t\(.path)"' "$BORG_REGISTRY")
    export TMUX_MOCK_PANES
}

# --porcelain and the deep dive print raw timestamps, so these are fixed dates. `alpha`'s summary is
# deliberately past 80 chars: _borg_link_porcelain cuts at 80 with NO ellipsis (the overview cuts at
# 50 WITH one), and the two limits have been silently different since the command was written.
#
# THREE REPOSITORIES SHARE THE IDLE+UNPINNED BUCKET ON PURPOSE. The sort has three keys
# (core.repository_sort_key) and the third -- `last_activity`, NEWEST FIRST since derive-dont-store S1
# (it was oldest first) -- is only observable when two rows tie on the first two. With one repository
# per bucket, reversing that key or dropping it entirely renders byte-identically. It is also the key
# that orders a REAL registry, where nearly every row is idle and unpinned.
# `golf` carries NO status field at all: with no live agent pane the deriver makes it "idle"
# (facts.status_word), which is why a renderer's own "unknown" fallback is unreachable in practice --
# this pins the derivation that shadows it.
_link_registry_porcelain() {
    cat > "$BORG_REGISTRY" <<'EOF'
{
  "repositories": {
    "alpha": {"path": null, "source": "cli", "status": "idle",
              "last_activity": "2026-08-01T10:00:00Z",
              "summary": "Alpha porcelain summary running well past the eighty character cut so truncation is pinned."},
    "bravo": {"path": null, "source": "desktop", "status": "waiting",
              "last_activity": "2026-08-02T10:00:00Z", "summary": "Bravo is waiting."},
    "charlie": {"path": null, "source": "coco", "status": "active",
                "last_activity": "2026-08-03T10:00:00Z", "summary": "Charlie is active."},
    "delta": {"path": null, "source": "cli", "status": "archived",
              "last_activity": "2026-08-04T10:00:00Z", "summary": "Delta is archived."},
    "echo": {"path": null, "source": "cli", "status": "idle", "pinned": true,
             "last_activity": "2026-08-05T10:00:00Z", "summary": "Echo is pinned."},
    "foxtrot": {"path": null, "source": "cli", "status": "idle",
                "last_activity": "2026-07-01T10:00:00Z", "summary": "Foxtrot ties alpha's bucket."},
    "golf": {"path": null, "source": "cli",
             "last_activity": "2026-06-01T10:00:00Z", "summary": "Golf has no status field."}
  }
}
EOF
    _link_seed_checkpoints
}

# Workspaces backing the overview's two AGGREGATE sections. The fourth assimilated file exists so
# "newest 3 by filename DESC" is actually proven to drop one rather than just happening to fit.
_link_build_overview_ws() {
    local root="${BATS_TEST_TMPDIR}/ws"
    mkdir -p "$root/alpha/docs/plans/directives" "$root/alpha/docs/plans/assimilated" \
             "$root/bravo/docs/plans/directives" "$root/bravo/docs/plans/assimilated"

    printf '# Alpha directive one\n' > "$root/alpha/docs/plans/directives/2026-01-01-alpha-one.md"
    printf '# Alpha directive two\n' > "$root/alpha/docs/plans/directives/2026-01-02-alpha-two.md"
    printf '# Bravo directive\n'     > "$root/bravo/docs/plans/directives/2026-01-03-bravo-one.md"

    printf '# Alpha shipped first\nShipped: 2026-01-15\n' \
        > "$root/alpha/docs/plans/assimilated/2026-01-15-alpha-first.md"
    printf '# Alpha shipped old\nShipped: 2026-02-01\n' \
        > "$root/alpha/docs/plans/assimilated/2026-02-01-alpha-old.md"
    printf '# Bravo shipped\nShipped: 2026-02-02\n' \
        > "$root/bravo/docs/plans/assimilated/2026-02-02-bravo.md"
    printf '# Alpha shipped new\nShipped: 2026-02-03\n' \
        > "$root/alpha/docs/plans/assimilated/2026-02-03-alpha-new.md"
}

# `hotel`'s display_name is 26 CHARACTERS ON PURPOSE, past `render._COL_REPOSITORY`'s floor of 20. Every
# name in every fixture used to be short, so no golden had ever rendered the overflow case -- and the
# board's header, padded from the same constant the rows treated as a MINIMUM, silently stopped
# describing its own columns for any name over 20. Two REAL registered repositories trigger it today
# (`pytest-coverage-impact` 22, `reveal-data-consistency` 23). This is the fixture that makes the
# widened REPOSITORY column a golden fact rather than a unit-test one.
#
# Covers, in one render: the pin mark, the "waiting <<<" status decoration, all three source badges
# ([C]/[X]/[D]), the "(no summary)" default, the 50-char summary cut WITH ellipsis, the display_name
# override and its fallback, five relative-time buckets including "never", the idle+unpinned tie
# broken by last_activity newest first (see _link_registry_porcelain's note -- same reason), and both
# aggregate sections. active+waiting is 2, under the default BORG_MAX_ACTIVE=3, so the capacity
# warning stays out of this golden and is tested on its own.
#
# `just now` (<60s) is the one _borg_relative_time bucket deliberately NOT pinned in a golden: it has
# under a minute of headroom between fixture write and render, so a stalled runner would flip it to
# "1m ago" and fail on timing rather than on behavior. Every other bucket has >= 30 minutes of slack.
_link_registry_overview() {
    local root="${BATS_TEST_TMPDIR}/ws"
    local t_alpha t_bravo t_charlie t_echo t_foxtrot t_hotel
    t_alpha=$(_link_iso_ago 7200)      # "2h ago"
    t_bravo=$(_link_iso_ago 93600)     # "yesterday"
    t_charlie=$(_link_iso_ago 10800)   # "3h ago"
    t_echo=$(_link_iso_ago 432000)     # "5d ago"
    t_foxtrot=$(_link_iso_ago 1800)    # "30m ago"
    t_hotel=$(_link_iso_ago 172800)    # "2d ago"

    cat > "$BORG_REGISTRY" <<EOF
{
  "repositories": {
    "alpha": {"path": "$root/alpha", "source": "cli", "status": "idle",
              "last_activity": "$t_alpha",
              "summary": "Alpha carries a long summary so the fifty character overview cut is pinned."},
    "bravo": {"path": "$root/bravo", "source": "desktop", "status": "waiting",
              "last_activity": "$t_bravo", "summary": "Bravo is waiting."},
    "charlie": {"path": null, "source": "coco", "status": "active",
                "last_activity": "$t_charlie"},
    "echo": {"path": null, "source": "cli", "status": "idle", "pinned": true,
             "last_activity": "$t_echo", "summary": "Echo is pinned."},
    "foxtrot": {"path": null, "source": "cli", "status": "idle",
                "last_activity": "$t_foxtrot", "summary": "Foxtrot ties alpha's bucket."},
    "golf": {"path": null, "source": "cli", "status": "idle",
             "summary": "Golf has never been active."},
    "hotel": {"path": null, "source": "cli", "status": "idle", "display_name": "hotel-renamed-and-then-some",
              "last_activity": "$t_hotel", "summary": "Hotel renders under its display_name."},
    "india": {"path": null, "source": "cli", "status": "archived",
              "last_activity": "$t_hotel", "summary": "India is archived."}
  }
}
EOF
    _link_seed_checkpoints
}

# Deep-dive workspace: every optional section populated at once.
#
# FIVE checkpoints, not three, and their mtimes deliberately CONTRADICT their filenames. The renderer
# does `find | sort -r | head -3` (borg.zsh:466) -- a sort by NAME, then a cap at 3 -- and then prints
# `head -20` of the first. With three same-length files whose mtimes agreed with their names, none of
# that was observable: a port that listed five, or sorted by mtime, or printed whole checkpoints,
# rendered byte-identically. Here the newest NAME (08-05) has the OLDEST mtime and carries 25 lines,
# so name-vs-mtime, the 3-cap and the 20-line cut each show up in the byte diff.
#
# Exactly ONE assimilated file, on purpose. Ordering there is a known bug this port is expected to
# FIX (_borg_read_assimilated's `(NOm)` -- see the dedicated flip test), and baking a 4-file ordering
# into the golden would mean fixing the bug forces a golden regeneration, which A4 rules out as a
# parity proof. The ordering fixture lives in _link_build_deep_assim_ws instead, feeding a substring
# test designed to flip.
_link_build_deep_ws() {
    local d="${BATS_TEST_TMPDIR}/ws/delta" i
    mkdir -p "$d/.borg/checkpoints" "$d/docs/plans/directives" "$d/docs/plans/assimilated"

    # THE OBJECTIVE IS A WRAPPED THREE-LINE PARAGRAPH, which is what a real one is: this tree
    # hard-wraps prose at 120 columns and borg-collective's own PROJECT_PLAN.md has exactly this
    # shape. It used to be one short line here, so the golden could not see either half of the defect
    # that pairing hid -- `core.plan_objective` read only the FIRST physical line (the shell's
    # `head -1`, transcribed), and `_focus_section` then printed whatever it got with no fold, unlike
    # every other prose field in the section. The page emitted a 129-column line ending on a dangling
    # comma. Now the golden pins the reassembled paragraph AND its fold.
    cat > "$d/PROJECT_PLAN.md" <<'EOF'
# Project Plan: Delta

## Objective

Keep the delta fixture stable so the deep dive renders identically on every run,
including the objective, which is deliberately a wrapped paragraph rather than one
short line, so the fold is pinned by bytes and not only by a unit test.

## Acceptance Criteria

- [x] First criterion, already met.
- [ ] Second criterion, outstanding.
- [ ] Third criterion, outstanding.
EOF

    printf '# Checkpoint one\n\nBody one.\n'   > "$d/.borg/checkpoints/2026-08-01-1000.md"
    printf '# Checkpoint two\n\nBody two.\n'   > "$d/.borg/checkpoints/2026-08-02-1000.md"
    printf '# Checkpoint three\n\nBody three.\n' > "$d/.borg/checkpoints/2026-08-03-1000.md"
    printf '# Checkpoint four\n\nBody four.\n'  > "$d/.borg/checkpoints/2026-08-04-1000.md"
    {
        printf '# Checkpoint five\n'
        printf '**tl;dr** — Delta keeps the deep dive deterministic.\n\n'
        for i in {3..25}; do printf 'body line %02d\n' "$i"; done
    } > "$d/.borg/checkpoints/2026-08-05-1000.md"
    # Newest name gets the oldest mtime and vice versa: proves the sort is by name, not mtime.
    touch -t 202601010000 "$d/.borg/checkpoints/2026-08-05-1000.md"
    touch -t 202602010000 "$d/.borg/checkpoints/2026-08-04-1000.md"
    touch -t 202603010000 "$d/.borg/checkpoints/2026-08-03-1000.md"
    touch -t 202604010000 "$d/.borg/checkpoints/2026-08-02-1000.md"
    touch -t 202605010000 "$d/.borg/checkpoints/2026-08-01-1000.md"

    printf '# Delta directive one\n' > "$d/docs/plans/directives/2026-04-01-delta-one.md"
    printf '# Delta directive two\n' > "$d/docs/plans/directives/2026-04-02-delta-two.md"

    printf '# Delta shipped only\nShipped: 2026-03-01\n' > "$d/docs/plans/assimilated/2026-03-01-delta-only.md"
}

# Replaces the single assimilated file with four, mtimes set explicitly because
# _borg_read_assimilated orders by mtime and file-creation order is not a contract. Used ONLY by the
# ordering test, so the deep-dive golden stays stable when the `(NOm)` bug is fixed.
_link_build_deep_assim_ws() {
    local d="${BATS_TEST_TMPDIR}/ws/delta"
    rm -f "$d/docs/plans/assimilated/"*.md
    printf '# Delta shipped A\nShipped: 2026-03-01\n' > "$d/docs/plans/assimilated/2026-03-01-delta-a.md"
    printf '# Delta shipped B\nShipped: 2026-03-02\n' > "$d/docs/plans/assimilated/2026-03-02-delta-b.md"
    printf '# Delta shipped C\nShipped: 2026-03-03\n' > "$d/docs/plans/assimilated/2026-03-03-delta-c.md"
    printf '# Delta shipped D\nShipped: 2026-03-04\n' > "$d/docs/plans/assimilated/2026-03-04-delta-d.md"
    touch -t 202603010000 "$d/docs/plans/assimilated/2026-03-01-delta-a.md"
    touch -t 202603020000 "$d/docs/plans/assimilated/2026-03-02-delta-b.md"
    touch -t 202603030000 "$d/docs/plans/assimilated/2026-03-03-delta-c.md"
    touch -t 202603040000 "$d/docs/plans/assimilated/2026-03-04-delta-d.md"
}

# `last_activity` MOVED FROM A FIXED DATE TO A RUN-TIME ONE IN AC2, and the reason is that one
# document now prints BOTH forms of it. Pre-AC2 the deep dive printed only the RAW timestamp, so a
# fixed date was the deterministic choice; post-AC2 the same page also carries the board, whose
# LAST ACTIVE column is relative -- and `core.relative_time`'s day bucket is `diff // 86400` with no
# saturation, so a fixed date renders "24d ago" today and "25d ago" tomorrow. Run-time now, landing
# in a stable bucket, with `_assert_link_golden` scrubbing the raw form. Either half alone leaves
# this golden failing on a calendar.
# No `last_activity`: since derive-dont-store S1 the page derives it from delta's own five checkpoints (the newest
# by NAME, 2026-08-05-1000), and its `active` from the live `claude` pane below (see _link_seed_checkpoints).
_link_registry_deep() {
    local d="${BATS_TEST_TMPDIR}/ws/delta"
    cat > "$BORG_REGISTRY" <<EOF
{
  "repositories": {
    "delta": {
      "path": "$d",
      "source": "cli",
      "status": "active",
      "claude_session_id": "sess-delta-0001",
      "tmux_window": "delta"
    }
  }
}
EOF
    export TMUX_MOCK_PANES=$'claude\t'"$d"
}

# The whole deep-dive arrangement in one call. Mirrors _link_registry_busy's shape: folding the tmux
# mock into the fixture makes it unforgettable by construction rather than by three copies of the
# same three lines.
_link_setup_deep() {
    _link_mock_tmux "delta"
    _link_build_deep_ws
    _link_registry_deep
}

_link_setup_porcelain() {
    _link_mock_tmux $'bravo\ncharlie'
    _link_registry_porcelain
}

# Four repositories -- three active plus one waiting -- each with a live `claude` pane (_link_seed_checkpoints),
# so each keeps its hook word.
# _borg_active_count counts waiting AND active (borg.zsh:115), so the total is 4: one over the
# default BORG_MAX_ACTIVE=3, and exactly ON the limit when the tests override it to 4.
_link_registry_busy() {
    _link_mock_tmux $'p1\np2\np3\np4'
    cat > "$BORG_REGISTRY" <<'EOF'
{
  "repositories": {
    "p1": {"path": null, "source": "cli", "status": "active", "last_activity": "2026-08-01T10:00:00Z"},
    "p2": {"path": null, "source": "cli", "status": "active", "last_activity": "2026-08-01T10:00:00Z"},
    "p3": {"path": null, "source": "cli", "status": "waiting", "last_activity": "2026-08-01T10:00:00Z"},
    "p4": {"path": null, "source": "cli", "status": "active", "last_activity": "2026-08-01T10:00:00Z"}
  }
}
EOF
    _link_seed_checkpoints
}

# ══════════════════════════════════════════════════════════════════════════════
# AC2 — the topological grid, in BOTH contexts, against two new goldens
# ══════════════════════════════════════════════════════════════════════════════
#
# ONE HARNESS, TWO CONTEXTS, THE SAME FIXTURES. That is what "the two contexts differ in breadth
# only" has to mean to be checkable: the same workspace, the same manifests, the same recorded sweep
# and fetch, rendered from a repository and from the workspace root, and the difference between the
# two goldens is a row set — never a header, never an order, never a section.
#
# WHAT IS RECORDED AND WHY IT IS THE FAN-OUT'S OUTPUT RATHER THAN THE FINISHED GRID.
# `sweep-acme.json` is `{"since", "tracks": [<recon track>]}` — exactly what recon.shell.fanout
# returns — so the Item validator, the resolve ladder, level assignment and the per-source receipt
# all still run on production code between the fixture and the page. A fixture of the finished grid
# would prove that JSON round-trips. `fetch-acme.json` records the ANSWERS for the same reason;
# see grid.replayed_items for why a raw GraphQL body would be the wrong depth.
#
# THE FETCH RECORDING COVERS ALL ELEVEN DECLARED REFS, not only the three the sweep omits, because
# that is what an unconditional targeted fetch actually asks for (cli._grid starts it over
# `selected_refs`, before the sweep, so it cannot be narrowed to "what the sweep missed"). The sweep
# still wins for the eight it answered — `resolve_state`'s ladder is swept > fetched > declared — so
# eight nodes read `state: from the sweep` and three read `from a targeted fetch`, and a precedence
# inversion moves eight lines of both goldens.

# Two sandbox repositories with REAL git origins, the two fixture manifests, and a seven-repository
# registry. Mirrors the shape a live machine has: a manifest declaring rows across three
# repositories lives under exactly ONE of them, and a repository with a git origin and no manifest
# (ledger) is the modal case — 13 of ~14 registered repositories.
#
# `infra` deliberately has NO git repository, so `borg link infra` exercises the first of the three
# STACKS diagnoses (no origin -> nothing to scope a stack to) without a fixture of its own.
_link_build_grid_ws() {
    local root="${BATS_TEST_TMPDIR}/ws" p
    export BORG_ORCHESTRATOR_ROOT="$root"

    for p in platform warehouse ledger; do
        mkdir -p "$root/$p"
        git -C "$root/$p" init -q -b trunk >/dev/null 2>&1
        git -C "$root/$p" remote add origin "https://github.com/acme/${p}.git" >/dev/null 2>&1
    done
    mkdir -p "$root/infra" "$root/atlas" "$root/relay" "$root/archive-tools"

    mkdir -p "$root/platform/.stacks" "$root/warehouse/.stacks"
    cp "${LINK_GOLDEN_DIR}/manifests/auth-hardening.json" "$root/platform/.stacks/"
    cp "${LINK_GOLDEN_DIR}/manifests/warehouse-rollout.json" "$root/warehouse/.stacks/"

    mkdir -p "$root/platform/docs/plans/directives" "$root/platform/docs/plans/assimilated" \
             "$root/warehouse/docs/plans/directives" "$root/warehouse/docs/plans/assimilated" \
             "$root/atlas/docs/plans/directives" \
             "$root/ledger/docs/plans/directives" "$root/ledger/docs/plans/assimilated"

    printf '# Scope keypair rotation to the warehouse tier\n' \
        > "$root/platform/docs/plans/directives/2026-08-21-scope-keypair-rotation.md"
    printf '# Retire password auth from the inventory service\n' \
        > "$root/platform/docs/plans/directives/2026-08-22-retire-password-auth.md"
    printf '# Schedule the eu maintenance window\n' \
        > "$root/warehouse/docs/plans/directives/2026-08-23-schedule-eu-window.md"
    printf '# Decide the tenant schema split\n' \
        > "$root/atlas/docs/plans/directives/2026-08-24-tenant-schema-split.md"
    printf '# Nightly close: move the reconciliation to the worker\n' \
        > "$root/ledger/docs/plans/directives/2026-08-25-nightly-close-worker.md"

    printf '# Base migration for scoped tokens\nShipped: 2026-08-20\n' \
        > "$root/platform/docs/plans/assimilated/2026-08-20-base-migration.md"
    printf '# Region cutover runbook\nShipped: 2026-08-18\n' \
        > "$root/warehouse/docs/plans/assimilated/2026-08-18-region-cutover-runbook.md"
    printf '# Close-of-day parity harness\nShipped: 2026-08-17\n' \
        > "$root/ledger/docs/plans/assimilated/2026-08-17-close-of-day-parity.md"

    _link_registry_grid
}

# The seven-repository registry the board renders in BOTH contexts.
#
# NO CORTEX PAUSE ROW HERE, deliberately. Its countdown is wall-clock derived and cannot be pinned in
# a golden without pinning a timing race; it keeps its own structural case ("link overview renders a
# cortex pause row under the paused repository"). active+waiting is 4 against the default
# BORG_MAX_ACTIVE=3, so the capacity warning DOES land in SIGNALS in both goldens — capacity is a
# property of the registry, not of the scope, and rendering it in only one context would be the
# breadth rule leaking into a section it does not govern.
_link_registry_grid() {
    local root="${BATS_TEST_TMPDIR}/ws"
    local t_platform t_warehouse t_infra t_ledger t_atlas t_relay
    t_platform=$(_link_iso_ago 7200)     # "2h ago"
    t_warehouse=$(_link_iso_ago 93600)   # "yesterday"
    t_infra=$(_link_iso_ago 10800)       # "3h ago"
    t_ledger=$(_link_iso_ago 1800)       # "30m ago"
    t_atlas=$(_link_iso_ago 432000)      # "5d ago"
    t_relay=$(_link_iso_ago 172800)      # "2d ago"

    cat > "$BORG_REGISTRY" <<EOF
{
  "repositories": {
    "platform": {"path": "$root/platform", "source": "cli", "status": "active", "pinned": true,
                 "last_activity": "$t_platform", "tmux_window": "platform",
                 "claude_session_id": "sess-platform-0007",
                 "summary": "Scoped keypair auth rollout."},
    "warehouse": {"path": "$root/warehouse", "source": "desktop", "status": "waiting",
                  "last_activity": "$t_warehouse",
                  "summary": "Key cutover blocked on the rollout run."},
    "infra": {"path": "$root/infra", "source": "coco", "status": "active",
              "last_activity": "$t_infra"},
    "ledger": {"path": "$root/ledger", "source": "cli", "status": "idle",
               "last_activity": "$t_ledger", "summary": "Nightly close reconciliation."},
    "atlas": {"path": "$root/atlas", "source": "cli", "status": "waiting",
              "last_activity": "$t_atlas", "summary": "Waiting on a schema decision."},
    "relay": {"path": "$root/relay", "source": "cli", "status": "idle",
              "last_activity": "$t_relay", "summary": "Relay has no summary yet."},
    "archive-tools": {"path": "$root/archive-tools", "source": "cli", "status": "idle",
                      "summary": "Nothing here since the fork."}
  }
}
EOF
    _link_seed_checkpoints
}

# The whole grid arrangement in one call, tmux mock included so it cannot be forgotten. The four
# active/waiting repositories need live `claude` panes (_link_seed_checkpoints) or the deriver shows them
# idle and the board's status column — and the capacity count — stop describing the fixture.
#
# `gh` IS MOCKED WITH A TRACE, not hidden from PATH. Hiding a binary asserts that a code path could
# not have run; a mock that APPENDS to $TRACE asserts that it did not. (Hiding is also the shape that
# broke on ubuntu-latest once already: `PATH=/usr/bin:/bin` assumes `gh` lives outside those
# directories, which is true on Homebrew and false on a GitHub runner.)
_link_setup_grid() {
    _link_mock_tmux "${1:-$'platform\nwarehouse\ninfra\natlas'}"
    cat > "$MOCK_BIN/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$TRACE"
exit 1
EOF
    chmod +x "$MOCK_BIN/gh"
    _link_build_grid_ws
}

# A LINKED WORKTREE OF `platform`, registered on its own (2026-10-13), with a checkpoint of its own that is
# OLDER by filename than its parent's. That ordering is the point: a union read across the repo group would
# put `platform`'s newer checkpoint (and summary) on the worktree's page, which is the defect Noah reported
# from borg-probes. The registry `repo` is written as `<platform path>/.git` -- the string the registry's own
# `path` implies -- so the head of the Queen board's group is chosen the same on every machine; `borg add`
# stores git's physical answer, which equals this wherever the path is already physical.
#
# `waiting` WITH A LIVE WINDOW (the caller passes it to _link_setup_grid), so the worktree's page carries a
# session row and the Queen board shows a `waiting <<<` worktree under an `active` repository.
#
# THE TWO GIT WRITES ARE DATED (derive-dont-store S1): last activity is derived from each directory's HEAD reflog,
# so the commit `worktree add` needs is dated at platform's own "2h ago" (an undated one would make platform "just
# now"), and the worktree's checkout entry at its "10m ago", which is what the worktree's row reads.
_link_add_worktree() {
    local root="${BATS_TEST_TMPDIR}/ws" wt="${BATS_TEST_TMPDIR}/ws/platform-feat" t_platform t_wt
    t_platform=$(_link_iso_ago 7200)  # "2h ago", platform's own
    t_wt=$(_link_iso_ago 600)         # "10m ago"
    GIT_AUTHOR_DATE="$t_platform" GIT_COMMITTER_DATE="$t_platform" \
        git -C "$root/platform" commit -q --allow-empty -m init >/dev/null 2>&1
    GIT_COMMITTER_DATE="$t_wt" git -C "$root/platform" worktree add -q -b feat/scope-rotation "$wt" >/dev/null 2>&1
    mkdir -p "$wt/.borg/checkpoints"
    printf '**tl;dr** — Scope rotation lives on the feature branch.\n\n## 5. Next Session\n\nFinish the rotation.\n' \
        > "$wt/.borg/checkpoints/2026-07-30-0900.md"
    jq --arg p "$wt" --arg r "$root/platform/.git" \
        '.repositories["platform-feat"] = {"path": $p, "source": "cli", "status": "waiting",
            "tmux_window": "platform-feat", "claude_session_id": "sess-feat-0009", "repo": $r}
         | .repositories.platform.repo = $r' "$BORG_REGISTRY" > "$BORG_REGISTRY.tmp" \
        && mv "$BORG_REGISTRY.tmp" "$BORG_REGISTRY"
    TMUX_MOCK_PANES+=$'\nclaude\t'"$wt"
    export TMUX_MOCK_PANES
}

_link_setup_grid_with_worktree() {
    _link_setup_grid $'platform\nwarehouse\ninfra\natlas\nplatform-feat'
    _link_add_worktree
}

# Point both network seams at their recordings. Exported UNCONDITIONALLY, including on the
# BORG_UPDATE_GOLDEN path: a regeneration that ran a live sweep would freeze one machine's network
# state as the oracle, which is the whole reason these seams exist.
_link_grid_seams() {
    export BORG_LINK_SWEEP_FIXTURE="${LINK_GOLDEN_DIR}/sweep-acme.json"
    export BORG_LINK_FETCH_FIXTURE="${LINK_GOLDEN_DIR}/fetch-acme.json"
}

# `zsh borg <args...>` from `$1`, stdout+stderr merged into `$2`.
_link_grid_run() {
    local dir="$1" out="$2"; shift 2
    ( cd "$dir" && BORG_MAP_DIR="${LINK_ALIAS:-${BATS_TEST_TMPDIR}}/map" zsh "$BORG" "$@" ) > "$out" 2>&1
}

# THE TRIPWIRE, AND IT RUNS BEFORE THE DIFF *AND* ON THE UPDATE PATH.
#
# A mistyped fixture path does not fail — `shell._read_sweep_fixture` degrades to a NAMED warning and
# a not-swept grid, exactly as it should for a human — and the first `BORG_UPDATE_GOLDEN=1` run would
# then freeze that degradation as the oracle. That is instance five of "a check pointed at the wrong
# thing does not fail, it reads as a pass". So the grid goldens are only allowed to exist if the
# document says the recordings actually replayed.
#
# DELIBERATE DEVIATION FROM THE AC2 SPEC, hand-executed rather than transcribed. The spec's predicate
# is `.grid.fetch.resolved == .grid.fetch.requested`. That cannot hold in both contexts and is not
# the property worth asserting: `requested` is the SCOPED ask (7 refs in repository scope, 11 in
# orchestrator scope) while `resolved` counts the rows in the recording, which is 11 either way —
# `_read_fetch_fixture` replays the whole file regardless of what was asked. The predicate below
# asserts what the spec was reaching for, and does it more directly: both replay warnings are present
# by name (a mistyped path produces "unreadable or invalid JSON" instead), the fetch reports `ok`, and
# NOTHING fell through to the bottom of the resolve ladder.
#
# AMENDED FOR AC4's PRECONDITION (2026-08-27). The predicate used to assert `unresolved == 0` and
# `fetch.status == "ok"`. Both became FALSE BY DESIGN the moment the precondition's own requirement
# landed: it says outright that "the AC2 fixtures cannot catch a regression here in either direction
# — neither manifest declares a `status` on any row", so a row that declares one had to be added, and
# a declared-only ref is by definition unresolved and by definition one the fetch could not answer.
# `warehouse-rollout.json`'s `acme/warehouse#75` is that row and it is the ONLY one.
#
# So the numbers are pinned EXACTLY rather than loosened to `>= 0`, which would have retired the
# tripwire while looking like a repair. A mistyped fixture path makes EVERY ref fall through, so an
# exact `unresolved == <the deliberate count>` still catches it — and now also catches a second
# accidental unresolved ref, which the old `== 0` could not distinguish from the first.
_link_grid_tripwire() {
    local probe="$1" name="$2" expect_unresolved="${3:-0}"
    jq -e --argjson unresolved "$expect_unresolved" '
        .grid.swept == true
        and .grid.since == "2026-05-28"
        and .grid.declared > 0
        and .grid.unresolved == $unresolved
        and .grid.fetch.status == (if $unresolved == 0 then "ok" else "degraded" end)
        and .grid.fetch.requested > 0
        and .grid.fetch.resolved > 0
        and (.grid.fetch.requested - .grid.fetch.resolved) <= $unresolved
        and ((.grid.warnings | map(select(startswith("sweep: replayed from fixture"))) | length) == 1)
        and ((.grid.warnings | map(select(startswith("fetch: replayed from fixture"))) | length) == 1)
    ' "$probe" > /dev/null || {
        echo "grid golden ${name}: the seams did not replay — refusing to diff or regenerate" >&2
        jq -c '{swept: .grid.swept, since: .grid.since, declared: .grid.declared,
                unresolved: .grid.unresolved, fetch: .grid.fetch, warnings: .grid.warnings}' "$probe" >&2 \
            || cat "$probe" >&2
        false
    }
}

# Byte-compare one manifest-bearing `borg link` invocation against its golden, from a chosen cwd.
# Usage: _assert_link_grid_golden <golden-name> <cwd> <borg args...>
_assert_link_grid_golden() {
    local name="$1" dir="$2"; shift 2
    _link_grid_seams
    _link_golden_alias "$@"

    local probe="${BATS_TEST_TMPDIR}/${name}.probe.json"
    _link_grid_run "$dir" "$probe" "$@" --json
    # HOW MANY REFS ARE DELIBERATELY UNRESOLVED IN THIS SCOPE. `warehouse-rollout.json`'s
    # `acme/warehouse#75` is the AC4-precondition row — declared `merged`, absent from both
    # recordings — so it resolves `declared` and counts as unresolved wherever its manifest is
    # SELECTED. Orchestrator scope selects both manifests; repository scope on `platform` selects
    # only `auth-hardening`, whose rows all resolve. Kept beside the call rather than inside the
    # tripwire so the number is visibly a property of the fixtures, not of the assertion.
    local expect_unresolved=0
    case "$name" in link-grid-orchestrator*|link-grid-queen-worktrees*) expect_unresolved=1 ;; esac
    _link_grid_tripwire "$probe" "$name" "$expect_unresolved"

    local raw="${BATS_TEST_TMPDIR}/${name}.raw" actual="${BATS_TEST_TMPDIR}/${name}.actual"
    _link_grid_run "$dir" "$raw" "$@"
    sed -e "s|${LINK_ALIAS:-@@none@@}|<TMP>|g" \
        -e "s|${BATS_TEST_TMPDIR}|<TMP>|g" \
        -e "s|${BATS_TEST_DIRNAME}|<TESTS>|g" \
        -e '/Last active:/ s|[0-9-]\{10\}T[0-9:]\{8\}Z|<TS>|g' "$raw" > "$actual"

    if [ -n "${BORG_UPDATE_GOLDEN:-}" ]; then
        mkdir -p "$LINK_GOLDEN_DIR"
        cp "$actual" "${LINK_GOLDEN_DIR}/${name}.golden"
    fi

    [ -f "${LINK_GOLDEN_DIR}/${name}.golden" ] || {
        echo "missing golden: ${name}.golden (regenerate with BORG_UPDATE_GOLDEN=1)" >&2
        false
    }
    run diff -u "${LINK_GOLDEN_DIR}/${name}.golden" "$actual"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
}

# ── mode 1/4: --porcelain ────────────────────────────────────────────────────

@test "contract: link --porcelain renders byte-identically to its golden" {
    _link_setup_porcelain
    _assert_link_golden link-porcelain link --porcelain
}

# Archived repositories are filtered out unless --all is passed; --all must also keep them LAST in the
# sort (status priority archived=3), not merely present somewhere in the listing.
@test "contract: link --porcelain --all admits archived repositories and sorts them last" {
    _link_setup_porcelain

    run_zsh_borg link --porcelain
    [ "$status" -eq 0 ]
    [[ "$output" != *"delta"* ]] || false

    run_zsh_borg link --porcelain --all
    [ "$status" -eq 0 ]
    [[ "$output" == *"delta"* ]] || false
    [[ "$output" == *"alpha"*"delta"* ]] || false
}

# EXTERNAL CONSUMER, stated precisely. `cmd_switch`'s fzf call reads exactly ONE producer: the
# listing piped into fzf comes from `cmd_ls --porcelain` — a separate duplicate implementation that
# PROJECT_PLAN.md's scope boundaries keep in zsh. That half is live, and it is what the
# 5-field/`--with-nth 1,3,5` assertion below pins.
#
# THE OTHER HALF'S STATED REASON HAS LAPSED, SAID PLAINLY RATHER THAN PAPERED OVER. This block used
# to call fzf's `--preview "borg link {1}"` the second producer and justify the `link --porcelain`
# assertions by it. That preview flag was retired on 2026-08-27; `cmd_switch` now passes no preview
# flag at all, so no fzf keystroke reaches `borg link` any more. What those assertions still pin is
# narrower and is not an fzf fact: `link --porcelain` emits the SAME 5-field row shape `cmd_ls` does,
# and a column-1 name is still an argument `borg link <repository>` renders. NO REPLACEMENT CONSUMER IS
# NAMED HERE, because there is not one to name — inventing a live justification for a check whose
# reason retired is how the previous sentence stayed wrong for a month.
#
# The two producers ALREADY diverge, which is why asserting the field shape against `link
# --porcelain` alone would have been asserting it in the wrong place: on an empty registry the
# porcelain surface prints nothing while `cmd_ls` prints the human "No repositories registered" line
# straight into the fzf stream — its `repository_count == 0` guard returns before the porcelain branch
# is ever consulted.
@test "contract: the fzf picker's two producers each keep their half of the contract" {
    _link_setup_porcelain

    # cmd_ls --porcelain is what fzf reads. Sourced directly, as tests/cli_contract.bats already
    # does for _borg_file_mtime, because no CLI arm reaches it any more.
    run bash -c "zsh -c \"set -- help; source '$BORG' >/dev/null 2>&1; cmd_ls --porcelain\" | awk -F'\t' '{print NF}' | sort -u"
    [ "$status" -eq 0 ]
    [ "$output" = "5" ]

    # borg link --porcelain must keep the same shape: it is the surface the port carries forward.
    run bash -c "zsh '$BORG' link --porcelain | awk -F'\t' '{print NF}' | sort -u"
    [ "$status" -eq 0 ]
    [ "$output" = "5" ]

    # DO NOT CLOSE THIS PIPE EARLY. Reading column 1 of row 1 as `... | head -1 | cut -f1` is the
    # obvious spelling and it is the wrong one: `head` exits after the first line, the printf loop in
    # _borg_link_porcelain (borg.zsh:273) then takes EPIPE on the next row, and zsh reports that on
    # STDERR as `_borg_link_porcelain:printf:28: write error: broken pipe`. bats `run` merges stderr
    # into $output, so the comparison saw the row PLUS two zsh diagnostics. It failed on both CI lanes
    # while passing locally because whether the loop's next write loses the race to head's exit is
    # timing-dependent — the class of green-locally/red-on-CI bug this whole file exists to catch.
    # The two field-count assertions above are immune: awk and sort both drain to EOF, so nothing
    # closes the pipe early. Take the field from bats' own $lines instead, over the same unpiped
    # invocation shape the golden assertions already use.
    run_zsh_borg link --porcelain
    [ "$status" -eq 0 ]
    [ "${lines[0]%%$'\t'*}" = "echo" ] || {
        printf 'first field was [%s] (status %s)\n' "${lines[0]%%$'\t'*}" "$status" >&2
        printf -- '--- full porcelain, octal-escaped ---\n' >&2
        printf '%s\n' "$output" | od -c >&2
        false
    }

    # ...and that column-1 name must be something `borg link {1}` can render.
    run_zsh_borg link echo
    [ "$status" -eq 0 ]
    [[ "$output" == *"Status:"* ]] || false
    [[ "$output" != *"Session ID:"* ]] || false
}

# THE PICKER FEED VS THE THREE CONTROL CHARACTERS THAT REACH A REGISTRY.
#
# `lib/registry.zsh`'s `_borg_registry_write` scrubs with `tr -d '\000-\010\013\014\016-\037'`,
# which deletes 0x00-0x08, 0x0B, 0x0C and 0x0E-0x1F. Read off that range rather than assumed --
# and verified by piping a byte-per-code probe through the same `tr` -- exactly three C0 whitespace
# characters survive to storage: 0x09 TAB, 0x0A LF, 0x0D CR. jq escapes each of them when it
# serializes, so they sit in the file as the two-character sequences `\t`, `\n`, `\r`.
#
# TWO INDEPENDENT DEFECTS SIT BETWEEN THAT FILE AND fzf's STDIN, and this case covers both because
# only the pair together is observable:
#
#   1. zsh's `echo` expands backslash escapes, so `echo "$registry" | jq` re-injects a RAW control
#      character into a JSON string literal and jq refuses the document. Under borg.zsh's `set -e`
#      cmd_ls then dies mid-function: measured, exit 5 with an EMPTY picker list.
#   2. Past that, `jq -r` hands back the DECODED string, so a 0x0A ends the TSV record early (a
#      second, selectable row whose field 1 is prose, which `cut -f1` passes to `_borg_do_switch`
#      as a repository name) and a 0x09 shifts every field right under `--with-nth 1,3,5`.
#
# ASSERTED ON COUNTS, NOT TEXT, deliberately. A text assertion (`[[ $output == *"top bottom"* ]]`)
# passes on a build that emits TWO rows, because the first row still ends where the assertion stops
# looking -- the phantom row is invisible to it. Record count and field count are the properties
# the picker actually depends on.
#
# THE STDERR ASSERTION IS LOAD-BEARING and is kept out of `$output`: bats `run` merges stderr in, so
# a jq diagnostic would otherwise splice into the very stream being counted. Captured to files.
#
# WHAT THE THREE CHARACTERS EACH ACTUALLY PROVE. The title used to say "through tab, newline and CR"
# and this paragraph then had to contradict it; the title now names only the two the oracle can kill,
# so the two agree and the paragraph below is the detail rather than the correction.
# Mutation-verified against two separate mutants, each of which this case kills on its own:
#   - restore `echo "$json" | jq` -> cmd_ls exits 5, zero records, jq diagnostic on stderr;
#   - drop the flatten -> FOUR records (a phantom `bottom` row) and a 6-field `bravo` row.
# But those deaths come from 0x0A and 0x09 SPECIFICALLY. `wc -l`, `cut` and `awk -F'\t'` all split on
# 0x0A and 0x09 and on NOTHING ELSE, so a CR-only mutant -- one that flattened tab and newline but
# left 0x0D alone -- would still yield 3 records of 5 fields and this oracle would go green. The
# `charlie` row is here because CR survives the scrub and corrupts how the terminal DRAWS the picker
# row, not because the counting oracle can see it. Do not read this case as evidence that the CR arm
# of the flatten is pinned; it is not, and a test that could pin it would have to assert on rendering.
_link_registry_control_chars() {
    cat > "$BORG_REGISTRY" <<'EOF'
{
  "repositories": {
    "alpha": {"path": null, "source": "cli", "status": "idle",
              "last_activity": "2026-08-01T10:00:00Z", "summary": "top\nbottom"},
    "bravo": {"path": null, "source": "cli", "status": "idle",
              "last_activity": "2026-08-02T10:00:00Z", "summary": "left\tright"},
    "charlie": {"path": null, "source": "cli", "status": "idle",
                "last_activity": "2026-08-03T10:00:00Z", "summary": "car\rret"}
  }
}
EOF
    _link_seed_checkpoints
}

@test "contract: the picker feed stays one 5-field record per repository through tab and newline" {
    _link_mock_tmux ""
    _link_registry_control_chars

    local out="${BATS_TEST_TMPDIR}/picker.tsv"
    local err="${BATS_TEST_TMPDIR}/picker.err"

    run bash -c "zsh -c \"set -- help; source '$BORG' >/dev/null 2>&1; cmd_ls --porcelain\" \
        > '$out' 2> '$err'"
    [ "$status" -eq 0 ] || { printf 'cmd_ls exited %s\n' "$status" >&2; cat "$err" >&2; false; }
    [ ! -s "$err" ] || { printf -- '--- unexpected stderr ---\n' >&2; cat "$err" >&2; false; }

    # ONE RECORD PER REPOSITORY. Three repositories in, three lines out — no phantom row, and no truncated
    # list from a mid-function errexit death.
    run bash -c "wc -l < '$out' | tr -d ' '"
    [ "$status" -eq 0 ]
    [ "$output" = "3" ] || { printf -- '--- picker feed, octal-escaped ---\n' >&2; od -c "$out" >&2; false; }

    # FIVE FIELDS ON EVERY RECORD. `sort -u` collapses to one value only when every row agrees, so a
    # shifted field on any single row shows up as a second line here. awk and sort both drain to EOF,
    # so nothing closes the pipe early (the EPIPE trap documented on the case above).
    run bash -c "awk -F'\t' '{print NF}' < '$out' | sort -u"
    [ "$status" -eq 0 ]
    [ "$output" = "5" ] || { printf -- '--- picker feed, octal-escaped ---\n' >&2; od -c "$out" >&2; false; }
}

# The empty-registry divergence noted above, pinned so the port cannot quietly adopt cmd_ls's
# behavior (which would push a human sentence into fzf's stream) or drop the silent-exit contract.
@test "contract: link --porcelain prints nothing at all on an empty registry" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{}}' > "$BORG_REGISTRY"

    run_zsh_borg link --porcelain
    [ "$status" -eq 0 ]
    [ -z "$output" ]

    run bash -c "zsh -c \"set -- help; source '$BORG' >/dev/null 2>&1; cmd_ls --porcelain\""
    [[ "$output" == *"No repositories registered"* ]] || false
}

# cmd_link's flag loop (borg.zsh:220-229) resolves porcelain BEFORE the repository branch, so
# `--porcelain` wins over a repository name; and the `*)` arm is last-wins, so `link a b` focuses b.
#
# THE SECOND HALF'S ASSERTION MOVED IN AC2, and the reason is the point of AC2 rather than a
# concession to it. Pre-AC2 the deep dive rendered ONE repository, so "alpha did not win" could be
# asserted as "alpha's summary is nowhere on the page". Post-AC2 every page carries the whole board,
# so alpha's summary is on it BY DESIGN and that assertion would now be asserting the board is
# broken. What "last name wins" actually means is which repository is IN FOCUS, so that is what this
# reads -- off the card, not off the page.
@test "contract: link flag precedence — porcelain beats a repository name, last repository name wins" {
    _link_setup_porcelain

    run_zsh_borg link --porcelain echo
    [ "$status" -eq 0 ]
    [[ "$output" == *$'\t'* ]] || false
    [[ "$output" != *"Session ID:"* ]] || false

    run bash -c "zsh '$BORG' link alpha echo 2>&1 | sed \$'s/\033\\\\[[0-9;]*m//g' \
        | sed -n '/^▸ IN FOCUS/,/^▸ REPOSITORIES/p'"
    [ "$status" -eq 0 ]
    [[ "$output" == "▸ IN FOCUS  echo"* ]] || false
    [[ "$output" == *"Echo is pinned."* ]] || false
    [[ "$output" != *"Alpha porcelain summary"* ]] || false
}

# ── mode 2/4: overview ───────────────────────────────────────────────────────

@test "contract: link overview renders byte-identically to its golden" {
    _link_mock_tmux $'bravo\ncharlie'
    _link_build_overview_ws
    _link_registry_overview
    _assert_link_golden link-overview link
}

# The HUMAN --all path had no coverage at all: the only --all test went through --porcelain, and the
# all-archived test takes the early return before the table is ever built. So the archived ROW —
# its `*)` status-color arm (borg.zsh:353-354) and its position at the bottom of the sort — was
# unrendered by any test. Same fixture as the golden above; `india` is simply filtered out of it.
@test "contract: link overview --all renders archived rows byte-identically to its golden" {
    _link_mock_tmux $'bravo\ncharlie'
    _link_build_overview_ws
    _link_registry_overview

    run_zsh_borg link
    [[ "$output" != *"india"* ]] || false

    _assert_link_golden link-overview-all link --all
}

# REWRITTEN in derive-dont-store S1. Was: the reap overlay downgrades a stale active row with no live WINDOW.
# Status is now derived from the panes (borg_core/link/facts.py): a row whose directory holds no live agent pane
# is idle whatever a hook last wrote, and one that holds a `claude` pane keeps its hook word. `ghosted` has a
# window by its name and a plain shell pane in its directory, and neither counts; `held` has no window at all.
@test "contract: link overview shows an active repository with no live agent pane as idle" {
    _link_mock_tmux "ghosted"
    local ghosted="${BATS_TEST_TMPDIR}/ws/ghosted" held="${BATS_TEST_TMPDIR}/ws/held"
    mkdir -p "$ghosted" "$held"
    export TMUX_MOCK_PANES=$'zsh\t'"$ghosted"$'\nclaude\t'"$held"
    cat > "$BORG_REGISTRY" <<EOF
{
  "repositories": {
    "ghosted": {"path": "$ghosted", "source": "cli", "status": "active"},
    "held": {"path": "$held", "source": "cli", "status": "active"}
  }
}
EOF

    run_zsh_borg link
    [ "$status" -eq 0 ]
    # Strip ANSI so the status column can be matched as plain text. The ESC is written with bash
    # ANSI-C quoting rather than a `\x1b` escape inside the sed script: BSD sed does not understand
    # `\x1b`, so the GNU-only form would silently fail to strip on the macOS contract leg.
    local plain
    plain=$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')
    [[ "$plain" =~ ghosted[[:space:]]+\[C\][[:space:]]+idle ]] || false
    [[ "$plain" =~ held[[:space:]]+\[C\][[:space:]]+active ]] || false
}

# ONE repository with an unparseable .borg/state.json used to blank the ENTIRE registry. jq's --argjson
# refuses the bad file, and the guard at lib/registry.zsh was `result=$(... | jq ...) ||
# result="$result"` — a no-op, because command substitution assigns BEFORE the `||` runs, so `result`
# was already empty when the fallback reassigned empty to empty. Every consumer of
# borg_registry_with_state saw an empty registry: `borg link` printed "No repositories registered. Run:
# borg scan", and next/switch/init/reap/watch saw nothing either. A partial write from a hook or a
# killed session was enough. The healthy repository must still receive its state overlay — asserted via
# its hook word `waiting`, which exists ONLY in state.json here (re-pointed from `last_activity` in
# derive-dont-store S1, which derives that from git and checkpoints): with its live `claude` pane, a merge
# that silently stopped merging would render `open`.
@test "contract: link survives one repository with a malformed state.json" {
    _link_mock_tmux ""
    local good="${BATS_TEST_TMPDIR}/ws/goodproj" bad="${BATS_TEST_TMPDIR}/ws/badproj"
    mkdir -p "$good/.borg" "$bad/.borg"
    printf '{"status":"waiting"}' > "$good/.borg/state.json"
    printf 'NOT JSON AT ALL' > "$bad/.borg/state.json"
    export TMUX_MOCK_PANES=$'claude\t'"$good"
    printf '{"repositories":{"goodproj":{"path":"%s","source":"cli","summary":"Good."},"badproj":{"path":"%s","source":"cli","summary":"Bad."}}}' \
        "$good" "$bad" > "$BORG_REGISTRY"

    run_zsh_borg link
    [ "$status" -eq 0 ]
    [[ "$output" != *"No repositories registered"* ]] || false
    [[ "$output" == *"goodproj"* ]] || false
    [[ "$output" == *"badproj"* ]] || false

    local plain
    plain=$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')
    # The overlay still ran for the healthy repository: `waiting` comes only from its state.json.
    [[ "$plain" =~ goodproj[[:space:]]+\[C\][[:space:]]+waiting ]] || false
    # And nothing from the merge loop leaked onto stdout. A bare `local merged` inside that loop
    # re-declares an already-declared parameter, which zsh PRINTS — sending `merged=$'{...'` into the
    # caller's jq. Hit for real while fixing this; guarded here so it cannot come back.
    [[ "$output" != *"merged="* ]] || false
}

# The reap overlay used to match live windows with `grep -qx "$tw"` — no -F, so the window NAME was
# compiled as a basic regex, and a repository `troth.site` was kept alive by a window `troth-site`.
#
# REWRITTEN in derive-dont-store S1: liveness is now a pane's DIRECTORY, owned by the registered path that
# is its longest whole-component prefix (facts.owner). The same class of bug is a string-prefix or regex
# match on paths: `dotted.name` must not be made live by a pane in the sibling `dotted-name`, nor `plain` by
# one in `plain-site`, while a pane in a subdirectory of `plain` still counts as `plain`'s.
@test "contract: a pane belongs to a repository by whole path components, not a string or regex match" {
    _link_mock_tmux ""
    local ws="${BATS_TEST_TMPDIR}/ws"
    mkdir -p "$ws/dotted.name" "$ws/dotted-name" "$ws/plain/src" "$ws/plain-site" "$ws/bare"
    export TMUX_MOCK_PANES=$'claude\t'"$ws/dotted-name"$'\nclaude\t'"$ws/plain/src"
    TMUX_MOCK_PANES+=$'\nclaude\t'"$ws/plain-site"
    cat > "$BORG_REGISTRY" <<EOF
{
  "repositories": {
    "dotted.name": {"path": "$ws/dotted.name", "source": "cli", "status": "active"},
    "plain": {"path": "$ws/plain", "source": "cli", "status": "active"},
    "bare": {"path": "$ws/bare", "source": "cli", "status": "active"}
  }
}
EOF

    run_zsh_borg link
    [ "$status" -eq 0 ]

    local plain
    plain=$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')
    # `dotted.name` must NOT be made live by the pane in `dotted-name`, nor `bare` by anything.
    [[ "$plain" =~ dotted\.name[[:space:]]+\[C\][[:space:]]+idle ]] || false
    [[ "$plain" =~ bare[[:space:]]+\[C\][[:space:]]+idle ]] || false
    # ...while a pane in `plain`'s own subdirectory still counts as live.
    [[ "$plain" =~ plain[[:space:]]+\[C\][[:space:]]+active ]] || false
}

# Same defect, same fix, in the other window-existence check the CLI uses (lib/tmux.zsh).
@test "contract: borg_tmux_window_exists matches a window name literally" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    has-session) exit 0 ;;
    list-windows) printf '%s\n' "dotted-name" ;;
esac
exit 0
EOF
    chmod +x "$MOCK_BIN/tmux"

    run zsh -c "set -- help; source '$BORG' >/dev/null 2>&1; borg_tmux_window_exists 'dotted.name'"
    [ "$status" -ne 0 ]

    run zsh -c "set -- help; source '$BORG' >/dev/null 2>&1; borg_tmux_window_exists 'dotted-name'"
    [ "$status" -eq 0 ]
}

@test "contract: link overview on an empty registry prints the scan hint and exits 0" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{}}' > "$BORG_REGISTRY"

    run_zsh_borg link
    [ "$status" -eq 0 ]
    [[ "$output" == *"No repositories registered. Run: borg scan"* ]] || false
}

# DECISION 3 (2026-10-13): a cwd that is neither the Queen root nor inside any registered path prints a SHORT page,
# never the overview. It says the directory is not a registered repository, offers `borg add` and
# `borg link --overview`, and exits 0. `--overview` from the same directory is still the Queen's page. This replaces
# the old premise ("an unregistered cwd falls back to the overview"), which the whole `link overview` family above
# used to lean on by running from wherever bats happened to be.
@test "contract: link from an unregistered directory prints the hint page, never the overview, and exits 0" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"registered-secret":{"path":null,"source":"cli","status":"idle"}}}' > "$BORG_REGISTRY"
    local stranger="${BATS_TEST_TMPDIR}/stranger"
    mkdir -p "$stranger"

    run bash -c "cd '$stranger' && zsh '$BORG' link --local"
    [ "$status" -eq 0 ]
    [[ "$output" == *"This directory is not a registered repository."* ]] || false
    [[ "$output" == *"borg add"* ]] || false
    [[ "$output" == *"borg link --overview"* ]] || false
    [[ "$output" != *"registered-secret"* ]] || false
    [[ "$output" != *"THE BORG COLLECTIVE"* ]] || false
    [[ "$output" != *"REPOSITORIES"* ]] || false

    run bash -c "cd '$stranger' && zsh '$BORG' link --local --overview"
    [ "$status" -eq 0 ]
    [[ "$output" == *"registered-secret"* ]] || false
    [[ "$output" != *"not a registered repository"* ]] || false
}

@test "contract: link overview prints the discovery tip when only one repository is registered" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle"}}}' > "$BORG_REGISTRY"

    run_zsh_borg link
    [ "$status" -eq 0 ]
    [[ "$output" == *"run 'borg scan' to discover repositories from session history"* ]] || false
}

# Distinct from the empty-registry branch above: repositories EXIST but all are filtered out, so the
# hint points at --all rather than at scan. Two archived repositories, not one, so the <=1 tip does not
# also fire and blur which branch produced the output.
@test "contract: link overview points at --all when every repository is archived" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"a1":{"path":null,"status":"archived"},"a2":{"path":null,"status":"archived"}}}' \
        > "$BORG_REGISTRY"

    run_zsh_borg link
    [ "$status" -eq 0 ]
    [[ "$output" == *"No repositories to show. Run: borg link --all"* ]] || false
}

@test "contract: link overview warns when active sessions exceed the default capacity" {
    _link_registry_busy

    run_zsh_borg link
    [ "$status" -eq 0 ]
    [[ "$output" == *"4 sessions need attention"* ]] || false
    [[ "$output" == *"(limit: 3)"* ]] || false
}

# A2 SEED. BORG_MAX_ACTIVE is assigned in borg.zsh WITHOUT `export`, so a `python3 -m` child inherits
# nothing — this asserts the knob is honored end to end and is the test that will catch it if the
# port forgets to pass it through. Under zsh today it passes because the var is read in-process.
#
# The positive anchors matter as much as the negative one: asserting only the ABSENCE of the warning
# would go green for any reason the overview rendered nothing at all — including the registry never
# reaching the child, which is precisely the failure this test exists to catch.
#
# The comparison is strict `>` (borg.zsh:408), so the boundary is the interesting value. 4-vs-3 fires
# and 4-vs-6 is silent, but BOTH of those hold under `>=` too; only 4-vs-4 tells them apart.
@test "contract: link overview honors an exported BORG_MAX_ACTIVE override, at and above the limit" {
    _link_registry_busy

    run env BORG_MAX_ACTIVE=6 zsh "$BORG" link
    [ "$status" -eq 0 ]
    [[ "$output" == *"p1"* ]] || false
    [[ "$output" == *"p4"* ]] || false
    [[ "$output" != *"sessions need attention"* ]] || false

    run env BORG_MAX_ACTIVE=4 zsh "$BORG" link
    [ "$status" -eq 0 ]
    [[ "$output" == *"p1"* ]] || false
    [[ "$output" != *"sessions need attention"* ]] || false

    run env BORG_MAX_ACTIVE=3 zsh "$BORG" link
    [ "$status" -eq 0 ]
    [[ "$output" == *"4 sessions need attention"* ]] || false
}

# The cortex pause row is the only per-repository line rendered BELOW its own table row, and the only
# one sourced from outside the registry ($BORG_DIR/cortex-wakes.json). Its countdown is wall-clock
# derived, so it is asserted structurally rather than pinned in a golden.
@test "contract: link overview renders a cortex pause row under the paused repository" {
    _link_mock_tmux ""
    # TWO repositories, only one paused: the pause row is bound to its repository by an awk join on the
    # repository field (borg.zsh:374). With a single-repository registry a port that printed the row under
    # EVERY repository, or ignored the repository field entirely, passed.
    printf '%s' '{"repositories":{"awake":{"path":null,"source":"cli","status":"idle","summary":"Awake.","last_activity":"2026-08-01T10:00:00Z"},"paused":{"path":null,"source":"coco","status":"idle","summary":"Paused.","last_activity":"2026-08-02T10:00:00Z"}}}' \
        > "$BORG_REGISTRY"

    local future
    future=$(_link_iso_ago -7200)  # negative offset = two hours in the FUTURE, so a wake is pending
    printf '{"wakes":[{"project":"paused","reset_at":"%s"}]}\n' "$future" > "$BORG_DIR/cortex-wakes.json"

    run_zsh_borg link
    [ "$status" -eq 0 ]

    local plain
    plain=$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')
    # Pin the countdown's SHAPE, not just the label. `_borg_cortex_countdown` renders "?" when
    # _borg_iso_to_epoch fails (the BSD/GNU `date` fallback chain) and "now" when the wake is past —
    # both of which satisfy a bare "resumes in" match, so this is the only assertion here that can
    # detect that fallback breaking. +7200s always renders as 1h 59m or 2h 0m.
    [[ "$plain" =~ resumes\ in\ [0-9]+h\ [0-9]+m ]] || false
    # The row must follow `paused`, and `awake` must have no pause row at all.
    [[ "$plain" == *"paused"*"resumes in"* ]] || false
    printf '%s\n' "$plain" > "${BATS_TEST_TMPDIR}/plain.txt"
    run grep -c 'resumes in' "${BATS_TEST_TMPDIR}/plain.txt"
    [ "$output" = "1" ]
}

# ── mode 3/4: deep dive ──────────────────────────────────────────────────────

@test "contract: link <repository> deep dive renders byte-identically to its golden" {
    _link_setup_deep
    _assert_link_golden link-deep link delta
}

# Every optional section is guarded by `[[ "$ppath" != "null" ]]`. A path-null repository (the shape
# every Desktop-sourced entry has) must render the header block and NOTHING else — no plan, no
# checkpoints, no directives, no assimilated, and no error from reading a path that isn't there.
#
# It is also the only fixture that reaches the header's DEFAULT values (borg.zsh:433-436), so the
# assertions name the values, not just the labels: a port that dropped `// "(unknown)"` and printed
# an empty column still satisfies `*"Session ID:"*`.
@test "contract: link <repository> deep dive omits every optional section for a path-null repository" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"nopath":{"path":null,"source":"desktop","status":"idle"}}}' \
        > "$BORG_REGISTRY"

    run_zsh_borg link nopath
    [ "$status" -eq 0 ]

    local plain
    plain=$(printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g')
    [[ "$plain" == *"Last active:  (never)"* ]] || false
    [[ "$plain" != *"Source:"* ]] || false
    [[ "$plain" != *"tmux window:"* ]] || false
    [[ "$plain" != *"Session ID:"* ]] || false
    [[ "$plain" != *"(no summary)"* ]] || false
    [[ "$plain" != *"Summary"* ]] || false
    [[ "$plain" != *"Last time:"* ]] || false
    [[ "$plain" != *"Path:"* ]] || false
    [[ "$plain" != *"Active Plan"* ]] || false
    [[ "$plain" != *"Recent Checkpoints"* ]] || false
    [[ "$plain" != *"Directives:"* ]] || false
    [[ "$plain" != *"Recently assimilated"* ]] || false
}

# AC5 of 2026-10-20-one-owned-next-list: the summary is `Last time:`, laid out WHOLE at the page width (98 columns) with
# a 4-column hanging indent, and no line ends in an ellipsis. It used to be folded at 70 by `fold -s` and re-indented
# with sed; those are gone, so the wrap is pinned structurally and by content: more than one line, every line after the
# first indented exactly four columns, no line wider than the page, and the words come back in order.
@test "contract: link <repository> deep dive wraps a long summary whole under Last time with a hanging indent" {
    _link_mock_tmux ""
    local words="" n
    for n in $(seq 1 40); do words="${words}word${n} "; done
    printf '{"repositories":{"wordy":{"path":null,"source":"cli","status":"idle","summary":"%s"}}}' "${words% }" \
        > "$BORG_REGISTRY"
    _link_seed_checkpoints

    run_zsh_borg link wordy
    [ "$status" -eq 0 ]

    printf '%s\n' "$output" | sed $'s/\033\\[[0-9;]*m//g' | sed -n '/^  Last time:/,/^$/p' \
        | sed '/^$/d' > "${BATS_TEST_TMPDIR}/summary.txt"

    run bash -c "cat '${BATS_TEST_TMPDIR}/summary.txt' | wc -l | tr -d ' '"
    [ "$output" -ge 2 ]
    run bash -c "tail -n +2 '${BATS_TEST_TMPDIR}/summary.txt' | grep -cv '^    [^ ]'"
    [ "$output" = "0" ]
    run bash -c "awk 'length > 98' '${BATS_TEST_TMPDIR}/summary.txt' | wc -l | tr -d ' '"
    [ "$output" = "0" ]
    run grep -c '…' "${BATS_TEST_TMPDIR}/summary.txt"
    [ "$output" = "0" ]
    run bash -c "tr -s ' \n' '  ' < '${BATS_TEST_TMPDIR}/summary.txt'"
    [[ "$output" == *"word1 word2 word3"*"word39 word40"* ]] || false
}

# FIXED BY THE PORT, as PROJECT_PLAN.md's signed Phase 1 deviation list records.
# `criteria_done=$(grep -c ... || echo 0)` (borg.zsh:459) used to capture BOTH grep's own "0" and
# the `|| echo 0` fallback when there was no match, because `grep -c` exits 1 on zero matches. The
# shell variable became the two-line string "0\n0" and the deep dive rendered
#   Progress: 0
#   0/2 criteria met
# across two lines. The golden fixture's leading `- [x]` is the only reason this never showed: a
# fresh plan with nothing completed — the common case — hit it every time. borg.zsh:458 mangled
# `criteria_total` the same way for a plan with no criteria at all. `core.plan_progress` returns
# ints, so the port renders this on one line, matching A4's amended text for the case below. (The
# pointer here used to be a `cli_contract.bats:<N>` self-reference; it was stale, and every numeric
# pointer at this file in the tree has since been re-anchored by @test name.)
@test "contract: link <repository> reports plan Progress as integers when no criteria are met" {
    _link_mock_tmux ""
    local d="${BATS_TEST_TMPDIR}/ws/nox"
    mkdir -p "$d"
    cat > "$d/PROJECT_PLAN.md" <<'EOF'
# Project Plan: Nox

## Objective

Nothing here is done yet.

## Acceptance Criteria

- [ ] First criterion, outstanding.
- [ ] Second criterion, outstanding.
EOF
    printf '{"repositories":{"nox":{"path":"%s","source":"cli","status":"idle","summary":"Fresh plan."}}}' "$d" \
        > "$BORG_REGISTRY"

    # THE PLAN LEFT THE HUMAN PAGE on 2026-10-13 (a directory's page is strictly the directory; the plan is a
    # repository-level section), so what is pinned here is the half that survives: `focus.plan` carries
    # integers, never the two-line "0\n0" string. The page says nothing about it.
    run bash -c "zsh '$BORG' link --json nox 2>/dev/null | jq -c '.focus.plan | [.met, .total]'"
    [ "$status" -eq 0 ]
    [ "$output" = "[0,2]" ]

    run_zsh_borg link nox
    [ "$status" -eq 0 ]
    [[ "$output" != *"Active Plan"* ]] || false
    [[ "$output" != *"criteria met"* ]] || false
}

@test "contract: link <repository> dies non-zero on a repository that is not registered" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"known":{"path":null,"status":"idle"}}}' > "$BORG_REGISTRY"

    run_zsh_borg link ghost-repository
    [ "$status" -ne 0 ]
    [[ "$output" == *"repository 'ghost-repository' not in registry"* ]] || false
    [[ "$output" == *"Run: borg add"* ]] || false
}

# THE (NOm) FIX LANDED. borg.zsh's deep dive used to glob `(NOm)`: `om` is newest-first by mtime,
# and `O` REVERSES it, so the deep dive's "Recently assimilated" used to list the three OLDEST
# plans -- disagreeing with the overview's aggregate (filename DESC), so the two sections of one
# command answered "recent" differently. PROJECT_PLAN.md's signed Phase 1 deviation list records
# fixing this: borg_core/link/shell.py's read_assimilated sorts by filename DESC, the same key the
# aggregate already used, giving the JSON contract one ordering instead of two.
#
# The 4-file ordering fixture lives HERE and not in the golden's workspace on purpose. If the golden
# also encoded the buggy order, fixing the bug would have forced regenerating a parity golden
# mid-port -- exactly what A4 says is not a parity proof. This test was designed to flip and did.
@test "contract: link <repository> assimilated is newest-first by filename (the (NOm) fix)" {
    _link_setup_deep
    _link_build_deep_assim_ws

    # READ OFF `--json` (2026-10-13): SHIPPED is a repository-level section and no longer on a directory's page.
    # `focus.assimilated` is the same list the page used to print, in the same order.
    run bash -c "zsh '$BORG' link --json delta 2>/dev/null | jq -r '[.focus.assimilated[].title] | join(\",\")'"
    [ "$status" -eq 0 ]
    [ "$output" = "Delta shipped D,Delta shipped C,Delta shipped B" ]
}

# THE EMPTY-DATE FIX. Reproduced against the owner's real registry post-merge, NOT by any fixture in
# this file: zsh's `IFS=$'\t' read -r slug title ship repository` COLLAPSES consecutive tabs (tab is a
# whitespace IFS char), so a plan with no "Shipped:" line shifted `repository` left into `ship`'s slot
# and rendered a bare, empty "()" after the title. See PROJECT_PLAN.md's A4 fourth deviation.
#
# A DEDICATED workspace/registry, not _link_build_overview_ws / _link_registry_overview: every
# assimilated fixture those builders feed carries a "Shipped:" line (see their own docstrings), and
# adding a Shipped:-less file to either would perturb link-overview.golden / link-overview-all.golden
# / link-deep.golden, which A4 forbids. "kilo" exists ONLY here. Two files so the aggregate section
# also proves a PRESENT ship date still renders its parens (the title-trailing-"(K1)" is verbatim
# title text, never the date's parens, and must survive untouched).
_link_build_noshipdate_ws() {
    local root="${BATS_TEST_TMPDIR}/ws-noshipdate"
    mkdir -p "$root/kilo/docs/plans/assimilated"
    printf '# Kilo unshipped (K1)\n' > "$root/kilo/docs/plans/assimilated/2026-05-02-kilo-noshipdate.md"
    printf '# Kilo shipped\nShipped: 2026-05-01\n' > "$root/kilo/docs/plans/assimilated/2026-05-01-kilo-dated.md"
}

_link_registry_noshipdate() {
    local root="${BATS_TEST_TMPDIR}/ws-noshipdate"
    cat > "$BORG_REGISTRY" <<EOF
{
  "repositories": {
    "kilo": {"path": "$root/kilo", "source": "cli", "status": "idle",
             "summary": "Kilo has one assimilated plan with no Shipped: line."}
  }
}
EOF
}

@test "contract: link overview assimilated omits parens when a plan has no Shipped: date" {
    _link_mock_tmux ""
    _link_build_noshipdate_ws
    _link_registry_noshipdate

    run_zsh_borg link
    [ "$status" -eq 0 ]
    [[ "$output" == *"[kilo] Kilo unshipped (K1)"$'\033''[0m'* ]] || false
    [[ "$output" != *"[kilo] Kilo unshipped (K1) ("* ]] || false
    [[ "$output" == *"[kilo] Kilo shipped (2026-05-01)"* ]] || false
    [[ "$output" != *"()"* ]] || false
}

@test "contract: link <repository> deep dive assimilated omits parens when a plan has no Shipped: date" {
    _link_mock_tmux ""
    _link_build_noshipdate_ws
    _link_registry_noshipdate

    # `focus.assimilated` carries an EMPTY ship_date for the undated plan (the page that used to print it
    # rendered a bare "()" from exactly this shape), and a directory's page prints no SHIPPED list at all.
    run bash -c "zsh '$BORG' link --json kilo 2>/dev/null | jq -c '[.focus.assimilated[] | [.title, .ship_date]]'"
    [ "$status" -eq 0 ]
    [ "$output" = '[["Kilo unshipped (K1)",""],["Kilo shipped","2026-05-01"]]' ]

    run_zsh_borg link kilo
    [ "$status" -eq 0 ]
    [[ "$output" != *"Kilo unshipped"* ]] || false
    [[ "$output" != *"()"* ]] || false
}

# ── mode 4/4: --brief ────────────────────────────────────────────────────────

# The `claude -p` INVOCATION stays in zsh (borg_core/proc.py DEVNULLs stderr and returns None rather
# than rc 124 on timeout, which would delete two shipped contracts). Everything else about this arm
# folded onto the document on 2026-08-27: it builds the same `--json` document every other arm
# builds, projects it into the prompt, and renders that same document on failure. What these cases
# preserve is the DISPATCH: the --brief arm reaches _borg_print_briefing rather than falling through
# to the overview, under BOTH of its names.
#
# The empty-registry early return alone was not enough to prove that. It only exercises a function
# the plan puts out of scope, and it left `--llm` — the second name for this arm (borg.zsh:223,
# `--brief|--llm`) — untested anywhere, so dropping the alias in the port would silently reroute
# `borg link --llm` into the lenient `-*) shift` arm and render the overview instead, suite green.
# Mocking `claude` on BORG_PATH_PREFIX is this file's established way past a real LLM call, so the
# non-empty-registry path both names actually take is reachable.
# ── the topological grid: B1–B16 ─────────────────────────────────────────────

@test "contract: link renders the repository context byte-identically to its golden" {
    _link_setup_grid
    _assert_link_grid_golden link-grid-repository "${BATS_TEST_TMPDIR}/ws" link platform
}

# B2. THE SAME GOLDEN, TWICE, FROM TWO INVOCATION SHAPES. `cd <repo> && borg link` is the modal human
# invocation and it is the one a scope-derived-but-argv-fed `_focus` silently breaks: the positional
# leg keeps IN FOCUS, `Status:`, QUEUED and SHIPPED while the cwd leg loses all four, and a harness
# that only ever renders the positional leg cannot see it. Diffing both against ONE file is what makes
# the equality a property rather than a pair of independent snapshots.
@test "contract: link renders the repository context identically from the positional and from the cwd" {
    _link_setup_grid
    _assert_link_grid_golden link-grid-repository "${BATS_TEST_TMPDIR}/ws" link platform
    _assert_link_grid_golden link-grid-repository "${BATS_TEST_TMPDIR}/ws/platform" link
}

# 2026-10-13. THE PAGE OF A LINKED WORKTREE, byte for byte, from the positional and from its own cwd (the
# same two-shape rule as the main checkout above). Its identity names the branch and the repository it is a
# worktree of; its checkpoint is its OWN even though its parent's is newer; nothing registry-wide is on it.
@test "contract: link renders a worktree's page byte-identically to its golden, from the positional and the cwd" {
    _link_setup_grid_with_worktree
    _assert_link_grid_golden link-grid-worktree "${BATS_TEST_TMPDIR}/ws" link platform-feat
    _assert_link_grid_golden link-grid-worktree "${BATS_TEST_TMPDIR}/ws/platform-feat" link
}

# THE UNION READ, AS A BATS CASE (the pytest one is test_cli's). `platform` holds `2026-08-01-0900.md`, the
# worktree `2026-07-30-0900.md`: with the repo-group union in `_focus` the worktree's page would lead with its
# parent's newer checkpoint and summary. MUTATION: put `core.repo_sources` back in `cli._focus`.
@test "contract: each of two worktrees of one repository shows only its own checkpoint" {
    _link_setup_grid_with_worktree
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws/platform-feat" "${BATS_TEST_TMPDIR}/feat.txt" link
    run grep -c 'Scope rotation lives on the feature branch' "${BATS_TEST_TMPDIR}/feat.txt"
    [ "$output" -ge 1 ]
    run bash -c "grep -c '2026-08-01-0900.md\|Scoped keypair auth rollout' '${BATS_TEST_TMPDIR}/feat.txt' || true"
    [ "$output" = "0" ]

    _link_grid_run "${BATS_TEST_TMPDIR}/ws/platform" "${BATS_TEST_TMPDIR}/main.txt" link
    run grep -c 'Scoped keypair auth rollout' "${BATS_TEST_TMPDIR}/main.txt"
    [ "$output" -ge 1 ]
    run bash -c "grep -c '2026-07-30-0900.md\|Scope rotation lives on the feature branch' '${BATS_TEST_TMPDIR}/main.txt' || true"
    [ "$output" = "0" ]
}

# THE QUEEN WITH A WORKTREE REGISTERED: one repository row with the worktree beneath it, and the note counting
# repositories. The un-grouped orchestrator golden below is DELIBERATELY left without a worktree, so it is the
# proof that a registry with no shared `repo` renders exactly as it always did. `--overview` from the worktree
# must be the same bytes as the Queen's own render: one file, two invocation shapes.
@test "contract: the Queen collapses a worktree under its repository, and --overview from the worktree is the same page" {
    _link_setup_grid_with_worktree
    # The unbudgeted page keeps the pictures under golden (`--full`); the page a reader gets by default is the compact
    # one (doorways S2), pinned by its own golden. Both shapes of invocation must still be the same bytes.
    _assert_link_grid_golden link-grid-queen-worktrees "${BATS_TEST_TMPDIR}/ws" link --full
    _assert_link_grid_golden link-grid-queen-worktrees "${BATS_TEST_TMPDIR}/ws/platform-feat" link --overview --full
    _assert_link_grid_golden link-grid-queen-worktrees-compact "${BATS_TEST_TMPDIR}/ws" link
    _assert_link_grid_golden link-grid-queen-worktrees-compact "${BATS_TEST_TMPDIR}/ws/platform-feat" link --overview
}

@test "contract: link renders the orchestrator context byte-identically to its golden" {
    _link_setup_grid
    _assert_link_grid_golden link-grid-orchestrator "${BATS_TEST_TMPDIR}/ws" link --full
    _assert_link_grid_golden link-grid-orchestrator-compact "${BATS_TEST_TMPDIR}/ws" link
}

# B4. THE INVARIANT IS AGAINST THE CONSTANT, NEVER AGAINST THE OTHER GOLDEN. Comparing the two
# renderings' header lists to each other goes green if both drift together; comparing each to its own
# list in `render` cannot. Since 2026-10-13 there are TWO lists, because the two contexts no longer differ in
# breadth only: the Queen prints `SECTIONS`, a directory prints `REPOSITORY_SECTIONS`, and `scope.kind`
# chooses. This reverses AC2's "never which sections exist" for repository scope, on purpose.
_link_spine_matches() {
    local cwd="$1" constant="$2" expected
    expected=$(PYTHONPATH="$BORG_HOME" python3 -c \
        "from borg_core.link import render; print('\n'.join(t for t, _ in render.$constant if t))")
    [ -n "$expected" ]
    _link_grid_run "$cwd" "${BATS_TEST_TMPDIR}/spine.raw" link
    run bash -c "sed \$'s/\033\\\\[[0-9;]*m//g' '${BATS_TEST_TMPDIR}/spine.raw' \
        | grep '^▸ ' | sed 's/  .*//' | sed 's/^▸ //'"
    [ "$output" = "$expected" ] || {
        printf 'cwd %s rendered:\n%s\nexpected (%s):\n%s\n' "$cwd" "$output" "$constant" "$expected" >&2
        false
    }
}

@test "contract: each link context renders its own section list, in order" {
    _link_setup_grid
    _link_grid_seams

    _link_spine_matches "${BATS_TEST_TMPDIR}/ws/platform" REPOSITORY_STACKS_SECTIONS
    _link_spine_matches "${BATS_TEST_TMPDIR}/ws" SECTIONS
}

# B5/B6. THE `Status:` INVARIANT, AND IT IS STRUCTURAL RATHER THAN LEXICAL. `sweep-acme.json`
# deliberately carries a pull request titled `chore(auth): Status: normalise the rollout report`,
# which is what a real sweep can hand the renderer at any moment. IN FOCUS being SECTION 2 — above
# REPOSITORIES and above STACKS — is what keeps `grep -m1` landing on the session status instead of
# on a stranger's PR title. Move IN FOCUS below STACKS and both halves go red.
@test "contract: exactly one Status: line in repository context and none in orchestrator context" {
    _link_setup_grid
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/repo.txt" link platform
    # A DIRECTORY'S PAGE CARRIES NO WIRE TEXT AT ALL since 2026-10-13: STACKS and the repository PR rows are
    # repository-level, so the poisoned title is simply not on it, and the card's line is the ONLY `Status:`.
    run bash -c "grep -c 'Status: normalise the rollout report' '${BATS_TEST_TMPDIR}/repo.txt' || true"
    [ "$output" = "0" ]
    run grep -c 'Status:' "${BATS_TEST_TMPDIR}/repo.txt"
    [ "$output" = "1" ]
    run bash -c "grep -m1 'Status:' '${BATS_TEST_TMPDIR}/repo.txt' | sed \$'s/\033\\\\[[0-9;]*m//g'"
    [[ "$output" == "  Status:"*"active" ]] || false

    # ...and the Queen's page has no card, while the poisoned title really is on it (otherwise the zero below
    # would prove nothing about the Queen).
    # --full: the compact page counts STACKS, so the PR title only appears on the unbudgeted page (doorways S2).
    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/orch.txt" link --full
    run grep -c 'Status: normalise the rollout report' "${BATS_TEST_TMPDIR}/orch.txt"
    [ "$output" -ge 1 ]
    run bash -c "grep -c '^  .Status:' '${BATS_TEST_TMPDIR}/orch.txt' || true"
    [ "$output" = "0" ]
}

# B7. `scope_for` honours a positional only when it is IN THE REGISTRY, so `borg link ghost` from the
# workspace root resolves to ORCHESTRATOR scope — the exact shape where a purely scope-derived
# `need_focus` skips `_focus`, skips the raise, and exits 0 with a full board. `bool(repository) or ...`
# preserves it.
#
# B8 (the raise happening BEFORE any aggregate collector runs) is not observable from bats — nothing
# the shell can see distinguishes "raised early" from "raised late". It lives in
# borg_core/link/test_cli.py as `test_an_unregistered_positional_raises_before_any_aggregate_collector_runs`,
# which monkeypatches both collectors to raise. Recorded here so the gap is a decision, not an
# oversight.
@test "contract: link <unregistered> dies non-zero from an orchestrator cwd too" {
    _link_setup_grid
    _link_grid_seams

    run bash -c "cd '${BATS_TEST_TMPDIR}/ws' && zsh '$BORG' link ghost-repository 2>&1"
    [ "$status" -ne 0 ]
    [[ "$output" == *"repository 'ghost-repository' not in registry"* ]] || false
    [[ "$output" != *"▸ REPOSITORIES"* ]] || false
}

# B9. skills/borg-link/SKILL.md runs a bare `borg link --json | jq '.directives |= (...)'`, and only
# borg-collective carries a `.borg-project` marker — so that call routes from INSIDE whatever
# repository the session is in. Scope-gating the aggregates would report zero directives for the whole
# collective at `.version == 2`, which references/fallback.md maps to "CLI path. Never fall back." A WRONG answer,
# not a missing one, and it is why DOCUMENT_VERSION could stay 2.
@test "contract: link --json carries every repository's directives from inside a repository" {
    _link_setup_grid
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/root.json" link --json
    _link_grid_run "${BATS_TEST_TMPDIR}/ws/platform" "${BATS_TEST_TMPDIR}/inside.json" link --json

    run jq -r '.scope.kind' "${BATS_TEST_TMPDIR}/inside.json"
    [ "$output" = "repository" ]
    run jq -e '.version == 2' "${BATS_TEST_TMPDIR}/inside.json"
    run jq -S '{directives, assimilated}' "${BATS_TEST_TMPDIR}/inside.json"
    local inside="$output"
    run jq -S '{directives, assimilated}' "${BATS_TEST_TMPDIR}/root.json"
    [ "$output" = "$inside" ]
    run jq '.directives | length' "${BATS_TEST_TMPDIR}/inside.json"
    [ "$output" = "5" ]
}

# B10. THE BOARD IS THE QUEEN'S (2026-10-13), AND `--overview` IS HOW A DIRECTORY ASKS FOR IT. This used to
# assert the opposite: that `borg link --local --all` from a repository session listed every repository, because
# skills/borg-switch/SKILL.md ran exactly that and read the table out of it. That skill now passes
# `--overview`, which forces the Queen view from any cwd; without it the same cwd gets only its own page.
@test "contract: borg link --local --all --overview from inside a repository lists every repository" {
    _link_setup_grid
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws/platform" "${BATS_TEST_TMPDIR}/board.txt" link --local --all --overview
    local p
    for p in platform warehouse infra ledger atlas relay archive-tools; do
        run grep -c -- "$p" "${BATS_TEST_TMPDIR}/board.txt"
        [ "$output" != "0" ] || { echo "board lost $p" >&2; false; }
    done
    run grep -c 'REPOSITORIES' "${BATS_TEST_TMPDIR}/board.txt"
    [ "$output" = "1" ]
    # The Queen has no scoped repository, so no row is marked.
    run bash -c "grep -c '◀' '${BATS_TEST_TMPDIR}/board.txt' || true"
    [ "$output" = "0" ]
}

@test "contract: borg link --local --all from inside a repository lists only that directory" {
    _link_setup_grid
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws/platform" "${BATS_TEST_TMPDIR}/page.txt" link --local --all
    local p
    # warehouse and infra are NOT checked: platform's open stack declares refs in them, and its picture names them (#534).
    for p in ledger atlas relay archive-tools; do
        run bash -c "grep -c -- '$p' '${BATS_TEST_TMPDIR}/page.txt' || true"
        [ "$output" = "0" ] || { echo "a directory's page named $p" >&2; false; }
    done
    run bash -c "grep -c 'REPOSITORIES' '${BATS_TEST_TMPDIR}/page.txt' || true"
    [ "$output" = "0" ]
}

# B11. The tripwire as a NAMED case, so a reader can see what the goldens are allowed to be cut from.
# Mistype either fixture path and this is what turns red — today that degrades to a warning and the
# first regeneration freezes the degradation as the oracle.
@test "contract: the grid goldens replayed a populated sweep and a populated fetch" {
    _link_setup_grid
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/probe.json" link --json
    _link_grid_tripwire "${BATS_TEST_TMPDIR}/probe.json" "orchestrator-probe" 1

    run jq '[.grid.manifests[].nodes[] | select(.state_source == "swept")] | length' "${BATS_TEST_TMPDIR}/probe.json"
    [ "$output" = "8" ]
    # FOUR since `acme/warehouse#78` joined warehouse-rollout.json: it is the unrecognized-`gate.kind`
    # row that makes `▸ NEXT`'s `unsure` group reachable, and its state lives in the FETCH recording
    # rather than the sweep one, which is the seam that keeps sweep-acme.json byte-stable.
    run jq '[.grid.manifests[].nodes[] | select(.state_source == "fetched")] | length' "${BATS_TEST_TMPDIR}/probe.json"
    [ "$output" = "4" ]
    # A degraded seam would still satisfy a count; assert the sweep's own PAYLOAD arrived.
    run jq -r '.grid.sources[0].source' "${BATS_TEST_TMPDIR}/probe.json"
    [ "$output" = "github" ]
}

# B12. HIDING A BINARY ASSERTS A PATH COULD NOT RUN; A TRACED MOCK ASSERTS IT DID NOT. `gh` is on
# PATH here and exits 1 if called, so removing the `if fixture:` short-circuit from `shell.sweep` or
# `shell.start_fetch` turns this red rather than silently producing a different grid.
@test "contract: the grid goldens spawn zero gh and zero adapter subprocesses" {
    _link_setup_grid
    _link_grid_seams
    : > "$TRACE"

    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/traced.txt" link
    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/traced2.txt" link platform

    run bash -c "grep -c '^gh ' '$TRACE' || true"
    [ "$output" = "0" ]
    # The adapter search path stays setup_temp_dirs' empty directory as belt and braces: with the
    # sweep seam live, `discover_adapters` is never even reached.
    run bash -c "ls -A '$BORG_RECON_ADAPTER_PATH' | wc -l | tr -d ' '"
    [ "$output" = "0" ]
    # ...and the render really did happen, so this is not passing on an empty run.
    run grep -c '▸ STACKS' "${BATS_TEST_TMPDIR}/traced.txt"
    [ "$output" = "1" ]
}

# B13. The fixture-replay warnings name their fixture by ABSOLUTE path and those fixtures live under
# `tests/`, NOT under $BATS_TEST_TMPDIR — so the single-expression scrub the four older goldens use
# does not cover them. Without the `<TESTS>` expression the grid goldens are green only on the
# machine that authored them. The warnings live in SIGNALS, which only the Queen's page prints (2026-10-13),
# so the two Queen goldens carry exactly two placeholders each and the three directory goldens carry none.
@test "contract: the grid goldens carry no absolute checkout path" {
    local g expected
    for g in link-grid-repository link-grid-worktree link-grid-orchestrator link-grid-queen-worktrees; do
        [ -f "${LINK_GOLDEN_DIR}/${g}.golden" ]
        run bash -c "grep -c '${BATS_TEST_DIRNAME}' '${LINK_GOLDEN_DIR}/${g}.golden' || true"
        [ "$output" = "0" ] || { echo "$g leaks \$BATS_TEST_DIRNAME" >&2; false; }
        run bash -c "grep -c '/Users/\\|/home/\\|/private/tmp' '${LINK_GOLDEN_DIR}/${g}.golden' || true"
        [ "$output" = "0" ] || { echo "$g leaks an absolute path" >&2; false; }
        # ...and the scrubbed placeholders really are there on the pages that print the warnings, so this
        # is not green on an empty file.
        expected=2
        case "$g" in link-grid-repository|link-grid-worktree) expected=0 ;; esac
        run bash -c "grep -c '<TESTS>/fixtures/link/' '${LINK_GOLDEN_DIR}/${g}.golden' || true"
        [ "$output" = "$expected" ] || { echo "$g carries $output <TESTS> placeholders, wanted $expected" >&2; false; }
    done

    # The compact goldens read their seams from a scratch directory of fixed length (`_link_golden_alias`), so they
    # name no checkout path at all: no `<TESTS>`, and the fixtures show as `<TMP>/...`.
    for g in link-grid-orchestrator-compact link-grid-queen-worktrees-compact; do
        [ -f "${LINK_GOLDEN_DIR}/${g}.golden" ]
        run bash -c "grep -c '/Users/\\|/home/\\|/private/tmp\\|/tmp/bg\\.\\|<TESTS>' '${LINK_GOLDEN_DIR}/${g}.golden' || true"
        [ "$output" = "0" ] || { echo "$g leaks a path" >&2; false; }
    done
}

# Doorways S2 (AC2): the compact Queen goldens ARE the one-screen page, so the screen contract is asserted on the
# files themselves: at most 100 visible columns on every line and at most 43 lines outside `▸ REPOSITORIES` (30, plus the
# STACKS budget of 12 and its pointer line, #534). The
# pytest contract (borg_core/link/test_screen_contract.py) covers 1 and 40 stacks; this is the end-to-end witness
# that the page the CLI prints, not only the renderer, holds the numbers. Escapes are stripped before measuring
# (SGR and OSC-8 are zero-width), exactly as `picture.visible_len` does.
@test "contract: the compact Queen goldens fit one screen" {
    local g plain widest outside
    for g in link-overview link-overview-all link-grid-orchestrator-compact link-grid-queen-worktrees-compact; do
        plain="${BATS_TEST_TMPDIR}/${g}.plain"
        perl -pe 's/\e\[[0-9;]*m//g; s/\e\]8;;[^\e]*\e\\//g' "${LINK_GOLDEN_DIR}/${g}.golden" > "$plain"
        widest=$(perl -CSD -ne 'chomp; print length($_), "\n"' "$plain" | sort -n | tail -1)
        [ "$widest" -le 100 ] || { echo "$g has a ${widest}-column line" >&2; false; }
        outside=$(awk '/^▸ /{inside = ($0 ~ /^▸ REPOSITORIES/)} !inside{n++} END{print n}' "$plain")
        [ "$outside" -le 43 ] || { echo "$g has ${outside} lines outside REPOSITORIES" >&2; false; }
    done
}

# B14. Node ids are a JUMP TARGET: each appears exactly twice on the page — once in a picture cell,
# once as a detail heading — so `*` in vim toggles between them with no plugin. Numbering per manifest
# instead of globally puts four `n1`s on the orchestrator page and breaks the jump for both repositories.
# A directory's page draws the picture of its open stacks and no detail cards (#534), so each id appears ONCE there:
# an id twice on a directory's page means a detail block came back.
@test "contract: every node id appears exactly twice in each Queen golden, and never on a directory's page" {
    local g
    for g in link-grid-orchestrator link-grid-queen-worktrees; do
        run bash -c "sed \$'s/\033\\\\[[0-9;]*m//g' '${LINK_GOLDEN_DIR}/${g}.golden' \
            | grep -oE '\\bn[0-9]+\\b' | sort | uniq -c | awk '{print \$1}' | sort -u"
        [ "$output" = "2" ] || { echo "$g node id counts: $output" >&2; false; }
    done

    # ...and the ids are contiguous from n1, globally across manifests.
    run bash -c "sed \$'s/\033\\\\[[0-9;]*m//g' '${LINK_GOLDEN_DIR}/link-grid-orchestrator.golden' \
        | grep -oE '\\bn[0-9]+\\b' | sort -u | sed 's/^n//' | sort -n | tr '\n' ' '"
    # n12 is `acme/warehouse#78`, the unrecognized-`gate.kind` row that makes `▸ NEXT`'s `unsure`
    # group reachable through the real loader; n13 is `acme/warehouse#75`, the AC4-precondition row.
    # #78 sorts ahead of #75 because it forks off the merged `#70` rather than continuing the lane, so
    # it ranks one level earlier. The list is spelled out rather than counted so that a node QUIETLY
    # VANISHING from the picture — which is what a renderer bug looks like from here — turns this red
    # instead of shortening a number nobody reads.
    [ "$output" = "1 2 3 4 5 6 7 8 9 10 11 12 13 " ]

    for g in link-grid-repository link-grid-worktree; do
        run bash -c "sed \$'s/\033\\\\[[0-9;]*m//g' '${LINK_GOLDEN_DIR}/${g}.golden' \
            | grep -oE '\\bn[0-9]+\\b' | sort | uniq -c | awk '{print \$1}' | sort -u"
        [ "$output" = "1" ] || { echo "$g node id counts: $output" >&2; false; }
    done
}

# The widest `▸ STACKS` picture row on a rendered page, in VISIBLE columns, printed to stdout.
#
# ONE COPY, TWO CALLERS (B15 and B15b), because the two cases must be measuring the same thing: B15
# compares the measurement to `PICTURE_BUDGET` and B15b compares it to the number the `--json` side
# published for the same render. A second transcription of this scan is a second definition of "a
# picture row", and the two cases would then be able to disagree about which rows they measured.
_link_widest_picture_row() {
    PYTHONPATH="$BORG_HOME" python3 -c '
import sys
from borg_core.link import picture

# A picture row is INDENTED by picture.INDENT and its first visible character is a glyph or a box
# character. The leading-indent test is load-bearing rather than belt-and-braces: the board`s
# horizontal rule is 90 unindented U+2500s, and without it this measures THAT and reports a page
# that blows the budget by 22 columns while every picture row fits.
frame = set("✔✗○●◌│├┤┬┴┼┌┐└┘─")
rows = []
# SCOPED TO THE STACKS SECTION, and that scoping arrived with AC4 rather than being belt-and-braces.
# `▸ NEXT` renders indented rows whose first visible character is a state glyph -- the exact
# heuristic below -- but they carry FULL refs, not the picture`s short ones, so measuring them
# reported the page as blowing PICTURE_BUDGET while every actual picture row fit. The old scan
# measured "any indented glyph-leading line anywhere on the page", which was only ever a proxy for
# "a picture row" and stopped being one the moment a second section printed a glyph.
inside = False
for line in open(sys.argv[1], encoding="utf-8").read().split("\n"):
    plain = picture._SGR_RE.sub("", picture._OSC8_RE.sub("", line))
    if plain.startswith("▸ "):
        inside = plain.startswith("▸ STACKS")
        continue
    if inside and plain.startswith(" " * picture.INDENT) and plain.strip()[:1] in frame:
        rows.append(line)
if not rows:
    raise SystemExit("no picture rows matched")
print(max(picture.visible_len(r) for r in rows))
' "$1"
}

_link_picture_budget() {
    PYTHONPATH="$BORG_HOME" python3 -c 'from borg_core.link import picture; print(picture.PICTURE_BUDGET)'
}

# B15. MEASURES THE GOLDEN, THEN PARSES THE CONFIG — never greps for a config string. A grep for
# `right:70:wrap` asserts that somebody typed a number, not that the picture fits inside it. The
# widest row is measured with `picture.visible_len`, the same primitive the renderer pads with, so a
# hyperlinked or coloured cell counts as its VISIBLE width rather than its byte length.
@test "contract: the widest picture row fits PICTURE_BUDGET and no preview-window flag survives" {
    local width
    width=$(_link_widest_picture_row "${LINK_GOLDEN_DIR}/link-grid-orchestrator.golden")
    [ "$width" -gt 0 ] || { echo "measured no picture rows at all" >&2; false; }
    [ "$width" -le "$(_link_picture_budget)" ]

    # THE PANE COMPARISON IS GONE BECAUSE THE PANE IS. `borg switch`'s fzf preview was retired on
    # 2026-08-27 (zero typed invocations in six months), taking `--preview-window right:70:wrap` with
    # it, so there is no longer a second number to check against. PICTURE_BUDGET is now the whole
    # bound — which is what `docs/plans/directives/2026-08-27-retire-unused-link-surfaces.md` requires
    # of the retirement: it must not silently take out the only executable check that the picture fits
    # anything. The budget stays 68 on its own merits; a future consumer that reintroduces a width
    # constraint should assert against ITS number here, not resurrect the deleted one.
    run grep -c -- '--preview-window' "$BORG"
    [ "$output" -eq 0 ]
}

# B15b. THE WIDTH-CHECK DIRECTIVE'S FIRST AC, ASSERTED AS A DIFFERENTIAL RATHER THAN AS A NUMBER.
#
# `cli._grid` stamps `grid.picture_width` from `picture.max_row_width`. Every pytest case around that
# stamp either supplies the condition that makes the derived value equal its default (an EMPTY
# registry asserted at 0), sets the field by hand (`test_render`), or exercises `max_row_width` as a
# pure function with no `cli` in the picture (`test_picture`) — so the whole feature could be replaced
# by the literal `0` with `make test` and `bats tests/` both green. Measured, before this case
# existed: it was.
#
# So this case derives the SAME NUMBER TWO INDEPENDENT WAYS from ONE fixture arrangement and compares
# them: the `--json` side's published integer, and a scan of the ANSI page the human render produced.
# Neither derivation reads the other. 61 is not written down anywhere here; moving a fixture ref moves
# both sides together, which is the property the directive asked for ("a `grid.picture_width` integer
# on the document, which `--json` consumers AND A BATS CASE can both assert against `PICTURE_BUDGET`")
# without leaving a hand-copied constant that nobody re-measures.
#
# MUTATIONS, both applied and confirmed red: `block["picture_width"] = 0` (published 0, measured 61),
# and deleting the stamp entirely (`jq` yields `null`, which is not the measured width either).
@test "contract: grid.picture_width is the width of the widest picture row the same run rendered" {
    _link_setup_grid
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/width.json" link --json
    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/width.txt" link --full

    local measured published
    measured=$(_link_widest_picture_row "${BATS_TEST_TMPDIR}/width.txt")
    published=$(jq -r '.grid.picture_width' "${BATS_TEST_TMPDIR}/width.json")

    # The page must actually HAVE a picture, or both sides agree on nothing and the case is decoration.
    [ "$measured" -gt 0 ] || { echo "the rendered page carried no picture rows" >&2; false; }
    [ "$published" = "$measured" ] || {
        echo "grid.picture_width=${published} but the rendered page's widest STACKS row is ${measured}" >&2
        false
    }
    [ "$published" -le "$(_link_picture_budget)" ]
}

# B16. `--deep` is parsed and IGNORED. It stays in the parser because ONE live copy of the dispatcher
# passes it — borg.zsh's positional arm, which every `borg link <repository>` routes through; delete the
# argument and argparse exits 2 wherever a caller swallows failure silently. The fzf preview and
# `drone status` were the two such callers named here until both were retired on 2026-08-27; the arm
# they shared is still live and still passes the flag.
#
# Corrected in AC2/S4: this said THREE copies, also naming bin/link-parity-harness and its byte-copy
# at ~/.claude/bin/. Neither ever passed `--deep` — the harness looped a bare positional — and S4
# retired the leg that looped. One copy on a silently-swallowing hot path is the entire argument.
@test "contract: link --local --deep <p> and link --local <p> render byte-identically" {
    _link_setup_grid
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/with-deep.txt" link --local --deep platform
    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/no-deep.txt" link --local platform

    run diff -u "${BATS_TEST_TMPDIR}/no-deep.txt" "${BATS_TEST_TMPDIR}/with-deep.txt"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; false; }
    run grep -c '▸ IN FOCUS' "${BATS_TEST_TMPDIR}/with-deep.txt"
    [ "$output" = "1" ]
}

# `--local` opts down from BOTH network rungs, so the grid still renders from what each manifest
# DECLARES -- which for these fixtures is nothing, so every node reaches the renderer with the state
# nobody resolved. A renderer that raised on an unrecognized token would take that path out.
#
# WHICH PATH, CORRECTED. This used to justify itself as "the hottest path in the tree (per-keypress
# fzf preview, per-window `drone status`)". BOTH of those consumers were retired on 2026-08-27, so
# that reason is dead and is NOT being swapped for an equally grand invented one. The `--local`
# caller that survives is `skills/borg-switch/SKILL.md`, which runs `borg link --local --all` before
# a switch prompt precisely so it never pays for a sweep. Unresolved-state rendering therefore still
# has a live consumer — an ordinary one, not a per-keypress one.
@test "contract: link --local renders every node without naming the unresolved token" {
    _link_setup_grid
    _link_grid_seams

    # THE QUEEN'S PAGE, not `link --local platform`: STACKS is a repository-level section and a directory's
    # page no longer prints it (2026-10-13). The Queen selects both manifests, so the count is every ref across
    # them that declared no state of its own (12 of the 13; `acme/warehouse#75` declares `merged`), not
    # `platform`'s seven.
    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/local.txt" link --local --full
    run grep -c 'platform#400' "${BATS_TEST_TMPDIR}/local.txt"
    [ "$output" != "0" ]
    run bash -c "grep -ci 'unknown' '${BATS_TEST_TMPDIR}/local.txt' || true"
    [ "$output" = "0" ]
    run grep -c 'nobody has an answer for this ref' "${BATS_TEST_TMPDIR}/local.txt"
    [ "$output" = "12" ]
    run grep -c 'declared refs unresolved' "${BATS_TEST_TMPDIR}/local.txt"
    [ "$output" = "1" ]
}

# One row of auth-hardening.json declares `review`, a word borg does not read as PR state. Both grid
# goldens resolve that row (the sweep answers platform#420), so they do not move; `--local` resolves
# nothing, so the page must NAME the word once, above the resolution line. The sibling case above
# counts three strings and stays unedited, which is why this line's text contains none of them.
@test "contract: link --local names a declared status word borg does not read, above the resolution line" {
    _link_setup_grid
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/local.txt" link --local --full
    run grep -c 'carry a word that is not a PR state' "${BATS_TEST_TMPDIR}/local.txt"
    [ "$output" = "1" ]
    run grep -c '"review" x1' "${BATS_TEST_TMPDIR}/local.txt"
    [ "$output" = "1" ]
    word_line=$(grep -n 'carry a word that is not a PR state' "${BATS_TEST_TMPDIR}/local.txt" | cut -d: -f1)
    resolved_line=$(grep -n 'declared refs unresolved' "${BATS_TEST_TMPDIR}/local.txt" | cut -d: -f1)
    [ "$word_line" -lt "$resolved_line" ]
}

# The MODAL repository: a git origin, no manifest. Six of its seven sections are strictly richer than
# what `borg link <repository>` showed before AC2 (which had no board and no chains at all), and the one
# empty section carries a DIAGNOSIS rather than a blank frame.
@test "contract: a repository with no manifest renders the directory page, and --json still names why its grid is empty" {
    _link_setup_grid
    _link_grid_seams

    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/ledger.txt" link ledger
    # TWO `▸` HEADERS SINCE 2026-10-13 (IN FOCUS, WAITING ON YOU): a directory's page is strictly the
    # directory, so STACKS and its three diagnoses left it. They were EIGHT before. The diagnosis inputs are
    # still on the wire, which is where this pins them: `grid.slug` and `grid.manifests` are what
    # `render._grid_placeholder` reads on the Queen's page, and what a `--json` consumer reads anywhere.
    run grep -c '▸ ' "${BATS_TEST_TMPDIR}/ledger.txt"
    [ "$output" = "2" ]
    run bash -c "grep -c 'no stack manifest declares work' '${BATS_TEST_TMPDIR}/ledger.txt' || true"
    [ "$output" = "0" ]
    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/ledger.json" link ledger --json
    run jq -c '[.grid.slug, (.grid.manifests | length), .grid.scope_kind]' "${BATS_TEST_TMPDIR}/ledger.json"
    [ "$output" = '["acme/ledger",0,"repository"]' ]

    # ...and a directory with no git origin at all has no slug to scope a chain to.
    _link_grid_run "${BATS_TEST_TMPDIR}/ws" "${BATS_TEST_TMPDIR}/infra.json" link infra --json
    run jq -c '[.grid.slug, (.grid.manifests | length)]' "${BATS_TEST_TMPDIR}/infra.json"
    [ "$output" = '["",0]' ]
}

# THE THIRD DIAGNOSIS, AND IT WAS DEAD CODE UNTIL THE GENERATED GOLDEN WAS READ. `repository_dir`
# returns "" for orchestrator scope BY CONTRACT, so a ladder that tests the slug before the scope
# answers "this directory has no GitHub origin" for `borg link` from the workspace root -- and the
# registry-wide sentence never renders anywhere. A pytest case that varies only `slug` against a
# hand-built grid block cannot see that; this runs the real document from the real cwd.
@test "contract: an orchestrator context with no manifests anywhere names the registry, not a directory" {
    _link_mock_tmux ""
    local root="${BATS_TEST_TMPDIR}/ws"
    mkdir -p "$root/solo"
    export BORG_ORCHESTRATOR_ROOT="$root"
    printf '{"repositories":{"solo":{"path":"%s","source":"cli","status":"idle","summary":"No manifests here."}}}' \
        "$root/solo" > "$BORG_REGISTRY"

    _link_grid_run "$root" "${BATS_TEST_TMPDIR}/orch-empty.txt" link
    run grep -c 'no stack manifests in the registry yet' "${BATS_TEST_TMPDIR}/orch-empty.txt"
    [ "$output" = "1" ]
    run bash -c "grep -c 'no GitHub origin' '${BATS_TEST_TMPDIR}/orch-empty.txt' || true"
    [ "$output" = "0" ]
}

@test "contract: link --brief and --llm both dispatch to the briefing path, not the overview" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export TRACE="${BATS_TEST_TMPDIR}/tmux-trace.log"
    : > "$TRACE"
    export TMUX_MOCK_HAS_SESSION=1
    export TMUX_MOCK_WINDOWS=""
    _mock_tmux
    # borg passes the prompt as ARGV, so this mock's stdin is whatever bats inherited. A bare
    # `cat >/dev/null` here hung the whole suite for 44 minutes (2026-09-18) when the caller's stdin
    # was an open pipe that never closed. Drain with a timeout instead: a real pipe still reads to
    # EOF instantly; an idle inherited stdin costs one second and moves on.
    cat > "$MOCK_BIN/claude" <<'EOF'
#!/usr/bin/env bash
while IFS= read -r -t 1 _; do :; done
echo "BRIEFING-FROM-MOCKED-CLAUDE"
exit 0
EOF
    chmod +x "$MOCK_BIN/claude"

    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle","summary":"Solo.","last_activity":"2026-08-01T10:00:00Z"}}}' \
        > "$BORG_REGISTRY"

    # THE NEGATIVE HALF IS LOAD-BEARING AND CONDITIONAL ON THE MOCK SUCCEEDING. Since the 2026-08-27
    # fold, `--brief`'s FALLBACK renders the full document, cube and all — so "no THE BORG COLLECTIVE"
    # asserts that the narrative arm was taken, not that the document is unreachable. That is exactly
    # what this case is for (dispatch, not layout), but a mock edited to exit non-zero would flip the
    # meaning silently rather than fail. Keep `exit 0` above.
    run_zsh_borg link --brief
    [ "$status" -eq 0 ]
    [[ "$output" == *"BRIEFING-FROM-MOCKED-CLAUDE"* ]] || false
    [[ "$output" != *"THE BORG COLLECTIVE"* ]] || false

    run_zsh_borg link --llm
    [ "$status" -eq 0 ]
    [[ "$output" == *"BRIEFING-FROM-MOCKED-CLAUDE"* ]] || false
    [[ "$output" != *"THE BORG COLLECTIVE"* ]] || false
}

# The empty-registry short circuit is a separate branch of the same arm: it must NOT reach `claude`.
#
# IT SURVIVED THE 2026-08-27 FOLD, WITH A NEW SOURCE. The sentence used to come from a registry read
# that found neither an active nor an inactive name; it now comes from the DOCUMENT's own
# `(.order // []) | length`, and NOT from `total_projects` — a deliberate correction, not a spelling.
# `core.assemble` fills `total_projects` from the UNFILTERED repository map on purpose (the page must be
# able to tell an empty registry from an all-archived one, and both emit `order: []`), so keying the
# short circuit on it stops it firing for an all-archived registry and pays `claude -p` to narrate a
# board with zero rows. `.order` is the post-archived-filter list, and it is exactly the list
# `_borg_print_briefing` projects into the prompt — the only count that answers "is there anything to
# narrate". It is deliberately NOT folded into the fallback page: an empty registry is
# the one case where a narrative has nothing to say, so paying `claude -p` to say it is pure waste.
# The negative assertion is what proves the short circuit fires — the fallback renders the cube.
@test "contract: link --brief on an empty registry returns early without an LLM call" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{}}' > "$BORG_REGISTRY"

    run_zsh_borg link --brief
    [ "$status" -eq 0 ]
    [[ "$output" == *"No repositories in registry. Run: borg scan"* ]] || false
    [[ "$output" != *"THE BORG COLLECTIVE"* ]] || false
}

# ── flag parity ──────────────────────────────────────────────────────────────

# cmd_link's `-*) shift` arm swallows ANY unknown flag and renders the overview at exit 0. A
# recon-shaped arm that `die`s on unknown flags would be a user-facing behavior change, so this pins
# the lenient behavior as the parity target.
#
# `--help` USED TO BE ASSERTED HERE TOO, and its removal is a deliberate PRODUCT change, not a test
# edited to go green: swallowing `--help` meant `borg link --help` rendered the swept overview
# (0.85s of network) instead of a usage line. S4 gave it an explicit arm, so the two shapes no
# longer take the same path. The lenient arm itself is byte-unchanged, and this case plus the
# gh-trace control in link_sweep.bats are together what pin that it still carries NO semantics.
@test "contract: link tolerates an unknown flag and still renders the overview at exit 0" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle","summary":"Solo."}}}' \
        > "$BORG_REGISTRY"

    run_zsh_borg link --totally-bogus
    [ "$status" -eq 0 ]
    [[ "$output" == *"THE BORG COLLECTIVE"* ]] || false
}

# S4 / AC1. All three assertions are load-bearing:
#   exit 0                       -- an implementation that `die`s also satisfies "no overview"
#   contains "usage: borg link"  -- the house style borg.zsh's `recon)` -h arm already uses
#   NOT "THE BORG COLLECTIVE"    -- rejects the overview AND a lazy reroute to cmd_help, which
#                                   prints the SAME cube banner as borg_core/link/render.py. It
#                                   also catches a missing `return`, which would print usage and
#                                   then sweep and render anyway, still at exit 0.
@test "contract: link --help and -h print usage instead of the overview (AC1)" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle","summary":"Solo."}}}' \
        > "$BORG_REGISTRY"

    local flag
    for flag in --help -h; do
        run_zsh_borg link "$flag"
        [ "$status" -eq 0 ]
        [[ "$output" == *"usage: borg link"* ]] || false
        [[ "$output" != *"THE BORG COLLECTIVE"* ]] || false
    done

    # Help outranks every other arm, including the one that shells out to `claude`. The scan banner
    # is what makes that falsifiable: move the help check below the --refresh block and
    # `borg link --refresh --help` fires a real `cmd_scan --llm` before printing its one line, and
    # both assertions above would still pass.
    run_zsh_borg link --refresh --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"usage: borg link"* ]] || false
    [[ "$output" != *"THE BORG COLLECTIVE"* ]] || false
    [[ "$output" != *"Scanning Claude session history"* ]] || false
}

# EXTERNAL CONSUMER (drone.zsh:1405): `drone link` is `exec borg link "${2:-${PWD##*/}}"`. It resolves
# `borg` from PATH, so this mocks `borg` (via BORG_DRONE_EXTRA_PATH, which drone.zsh honors after its
# own PATH reset) and asserts the forwarded argv — including the no-arg cwd-basename default, which
# is the ONLY caller that reaches _borg_link_deep's `${PWD##*/}` fallback.
@test "contract: drone link forwards the repository name to borg link, defaulting to the cwd basename" {
    setup_mock_bin
    export TRACE="${BATS_TEST_TMPDIR}/borg-trace.log"
    : > "$TRACE"
    cat > "$MOCK_BIN/borg" <<'EOF'
#!/usr/bin/env bash
echo "borg $*" >> "$TRACE"
exit 0
EOF
    chmod +x "$MOCK_BIN/borg"

    local drone="${BATS_TEST_DIRNAME}/../drone.zsh"
    run zsh "$drone" link delta
    [ "$status" -eq 0 ]

    local cwd_proj="${BATS_TEST_TMPDIR}/ws/echo"
    mkdir -p "$cwd_proj"
    run bash -c "cd '$cwd_proj' && zsh '$drone' link"
    [ "$status" -eq 0 ]

    run cat "$TRACE"
    [[ "$output" == *"borg link delta"* ]] || false
    [[ "$output" == *"borg link echo"* ]] || false
}

# ── python child environment (_borg_py) ──────────────────────────────────────
#
# borg.zsh assigns every config variable it owns WITHOUT `export`: BORG_DIR (borg.zsh:24),
# BORG_MAX_ACTIVE / BORG_CORTEX_WAKES (borg.zsh:43-48), BORG_REGISTRY (lib/registry.zsh:15),
# BORG_TMUX_SESSION (lib/tmux.zsh:5), BORG_REAP_STALE_HOURS (lib/reaper.sh:11). An in-process zsh
# function sees all of them; a `python3 -m` child sees none.
#
# That shipped as a live defect: borg_core/recon/cli.py read BORG_REGISTRY from the environment with
# no fallback, so `borg recon` died with "borg recon: no registry at " on every real invocation
# except `--adapters` (which returns before the check). It was invisible to the whole test suite
# because everything that reaches the Python path puts BORG_REGISTRY in the environment ITSELF --
# tests/test_helper/setup.bash exports it, the pytest suites monkeypatch it -- so the inheritance
# path was never once executed under test. These two cases execute it.

@test "contract: recon resolves the registry with no BORG_REGISTRY in the environment" {
    # BORG_RECON_ADAPTER_PATH is unset here for the same reason the two #113 cases above unset it,
    # and it is load-bearing for THIS assertion specifically. setup_temp_dirs now points that
    # variable at an empty directory (B7, so `borg link`'s sweep never shells to `gh`), and
    # `_select_adapters` dies with "no recon adapters found" BEFORE it can ever reach the
    # "no adapters matched" branch this test asserts on. Without the unset the test fails on a
    # message that has nothing to do with registry resolution.
    #
    # `--json` IS REQUIRED, NOT DECORATION (S4). `recon` retired as a human verb, so the dispatch
    # arm now `die`s before any Python runs unless a machine flag is present. Without `--json` this
    # case would still be non-zero and still not say "no registry at" -- two of its three assertions
    # would pass against a message that never reached the registry at all. `--json` changes nothing
    # else: borg_core/recon/cli.py:_run checks the registry BEFORE _sweep/_select_adapters and only
    # switches the RENDERER on json_only, so the guard's teeth are byte-identical. `--adapters` is
    # NOT interchangeable here -- _run_list_adapters returns before the registry check, which is the
    # exact escape hatch that let `borg recon` ship dead for a month.
    #
    # WHAT THIS CASE PROVES AND WHAT IT DOES NOT. It falsifies borg_core/paths.py losing its own
    # BORG_REGISTRY/BORG_DIR/XDG fallback. It does NOT falsify `_borg_py` dropping the variable:
    # borg.zsh:24 and lib/registry.zsh:14-15 derive the same path from the same inherited
    # environment that borg_core/paths.py derives, so both sides land on the same file either way.
    # The forwarding half needs a value no derivation can reach -- see the B8 case below.
    run zsh -c \
        "unset BORG_REGISTRY BORG_DIR BORG_RECON_ADAPTER_PATH; '$BORG' recon --json --sources deliberately-no-such-source"
    [ "$status" -ne 0 ]
    # Dying at adapter selection instead of the registry check is the proof it got that far.
    [[ "$output" != *"no registry at"* ]] || false
    [[ "$output" == *"no adapters matched"* ]] || false
}

# The link-side half of the same guard (the hardened spec's B8). `borg link --json` has NEITHER trap
# the recon case above relies on: borg_core/registry/shell.py:34-36 CREATES {"repositories":{}} when the
# file is absent, so a wrongly-resolved registry exits 0 with a structurally valid empty document
# and zero diagnostics.
#
# WHY config.zsh AND NOT "SEED THE DERIVED DEFAULT". B8's literal instruction — seed a uniquely
# named repository at the derived default and run with both variables unset — is worthless here, and
# that was measured rather than reasoned: borg.zsh:24 and lib/registry.zsh:14-15 derive
# BORG_DIR/BORG_REGISTRY with the SAME formula borg_core/paths.py uses, from the SAME environment
# the python3 child inherits, so deleting BOTH forwarding lines from _borg_py leaves the child
# resolving the identical sandbox path and the test green. $BORG_DIR/config.zsh (sourced at
# borg.zsh:41, after every default is applied) assigns a PLAIN, unexported shell variable that no
# derivation can reproduce — the child sees it ONLY if _borg_py names it. Same idiom and the same
# reason as the BORG_ORCHESTRATOR_ROOT probe further down this file.
#
# THE `unset` IS LOAD-BEARING. setup_temp_dirs EXPORTS both names and zsh keeps the export attribute
# across a bare reassignment, so without it config.zsh's value lands in the ENVIRONMENT and the
# child inherits the sentinel even with _borg_py gutted.
#
# ASSERT ON THE SENTINEL, NEVER ON STATUS. A mis-resolved registry is auto-created empty and exits
# 0; only a uniquely-named repository that cannot appear in an auto-created file discriminates.
@test "contract: link --json resolves the registry through a value no derivation can reach (B8)" {
    _link_mock_tmux ""
    local alt="${BATS_TEST_TMPDIR}/elsewhere/registry.json"
    mkdir -p "${BATS_TEST_TMPDIR}/elsewhere"
    printf '%s' \
        '{"repositories":{"b8-sentinel-zarquon":{"path":null,"source":"cli","status":"idle","summary":"S."}}}' \
        > "$alt"
    printf '%s' '{"repositories":{}}' > "$BORG_REGISTRY"
    printf 'BORG_REGISTRY=%s\n' "$alt" > "$BORG_DIR/config.zsh"

    run bash -c "zsh -c \"unset BORG_REGISTRY BORG_DIR; '$BORG' link --json\" | jq -r '.order[]'"
    [ "$status" -eq 0 ]
    [[ "$output" == *"b8-sentinel-zarquon"* ]] || false
}

# Mocks python3 itself and dumps the child's environment, so this asserts what the CHILD receives
# rather than what the parent happens to hold. Also pins that a caller-supplied value is carried
# through rather than the default being hardcoded -- which is the A2 mechanism the link port needs.
@test "contract: the python3 dispatch wrapper hands borg's config surface to the child" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export ENVDUMP="${BATS_TEST_TMPDIR}/child-env.txt"
    cat > "$MOCK_BIN/python3" <<'EOF'
#!/usr/bin/env bash
env > "$ENVDUMP"
exit 0
EOF
    chmod +x "$MOCK_BIN/python3"

    # THE `unset` IS WHAT GIVES THE LOOP BELOW TEETH FOR BORG_DIR AND BORG_REGISTRY, and it was
    # missing until S4. setup_temp_dirs EXPORTS both, and zsh keeps the export attribute across
    # borg.zsh:24 / lib/registry.zsh:15's bare reassignment, so the child inherited both through
    # the environment whether or not _borg_py named them -- vacuous for exactly the two names the
    # hardened spec's B8 is about. Measured after this change: deleting `BORG_DIR="$BORG_DIR"` from
    # _borg_py fails at `var=BORG_DIR count=0`; deleting `BORG_REGISTRY="$BORG_REGISTRY"` fails at
    # `var=BORG_REGISTRY count=0`. The `env BORG_MAX_ACTIVE=7` sub-assertion at the bottom keeps
    # its own inheritance and is deliberately left alone.
    run zsh -c "unset BORG_DIR BORG_REGISTRY; '$BORG' rm some-repository"
    [ "$status" -eq 0 ]
    [ -f "$ENVDUMP" ]

    local var
    for var in BORG_DIR BORG_REGISTRY BORG_MAX_ACTIVE BORG_REAP_STALE_HOURS BORG_TMUX_SESSION \
               BORG_ORCHESTRATOR_ROOT BORG_CORTEX_WAKES PYTHONPATH; do
        run grep -c "^${var}=" "$ENVDUMP"
        [ "$status" -eq 0 ]
        [ "$output" -ge 1 ]
    done

    run grep '^BORG_MAX_ACTIVE=' "$ENVDUMP"
    [ "$output" = "BORG_MAX_ACTIVE=3" ]

    run env BORG_MAX_ACTIVE=7 zsh "$BORG" rm some-repository
    [ "$status" -eq 0 ]
    run grep '^BORG_MAX_ACTIVE=' "$ENVDUMP"
    [ "$output" = "BORG_MAX_ACTIVE=7" ]
}

# ── meta ─────────────────────────────────────────────────────────────────────

# The threshold used to be `>= 8` against a bare `grep -c 'zsh'`, which also matched every mention of
# `borg.zsh`/`drone.zsh` in prose. With 160+ matches it would still have passed after deleting every
# test in the file. This counts actual INVOCATIONS instead, and sits just under the current count so
# it fails on a real deletion rather than on adding one more test.
@test "contract: this suite actually invokes zsh (guards against a well-meaning refactor)" {
    run bash -c "grep -cE 'run_zsh_borg|zsh \"\\\$BORG\"|zsh -c|zsh '\\''\\\$BORG'\\''' '${BATS_TEST_DIRNAME}/cli_contract.bats'"
    [ "$status" -eq 0 ]
    [ "$output" -ge 60 ]
}

# ── Phase 2: the borg link --json seam (A3) ─────────────────────────────────

@test "contract: link --json emits a document whose order and projects agree" {
    _link_setup_porcelain

    run bash -c "zsh '$BORG' link --json | jq -e '.projects and .generated_at and (.order | length) == (.projects | length)'"
    [ "$status" -eq 0 ]

    run bash -c "zsh '$BORG' link --json | jq -r '.order | length'"
    [ "$status" -eq 0 ]
    [ "$output" = "6" ]  # delta (archived) is filtered out

    run bash -c "zsh '$BORG' link --json | jq -r '.version'"
    [ "$status" -eq 0 ]
    [ "$output" = "2" ]
}

# RE-PINNED in derive-dont-store S1: within a status the newest last activity comes first (it was oldest first).
@test "contract: link --json orders pinned first, then status, then last_activity newest first" {
    _link_setup_porcelain

    run bash -c "zsh '$BORG' link --json | jq -r '.order | join(\",\")'"
    [ "$status" -eq 0 ]
    [ "$output" = "echo,bravo,charlie,alpha,foxtrot,golf" ]
}

@test "contract: link --json --all restores archived repositories to both order and projects" {
    _link_setup_porcelain

    run bash -c "zsh '$BORG' link --json --all | jq -r '.order | length'"
    [ "$status" -eq 0 ]
    [ "$output" = "7" ]

    run bash -c "zsh '$BORG' link --json --all | jq -r '.order[-1]'"
    [ "$status" -eq 0 ]
    [ "$output" = "delta" ]

    run bash -c "zsh '$BORG' link --json --all | jq -r '.projects.delta.status'"
    [ "$status" -eq 0 ]
    [ "$output" = "archived" ]

    run bash -c "zsh '$BORG' link --json --all | jq -r '.show_all'"
    [ "$status" -eq 0 ]
    [ "$output" = "true" ]
}

@test "contract: link --json stdout stays valid JSON when the registry write warning fires, and the focus path never triggers it" {
    if [ "$(id -u)" -eq 0 ]; then
        skip 'chmod force is a no-op for root'
    fi
    _link_setup_deep
    mkdir -p "$BORG_DIR/desktop"
    printf '{}' > "$BORG_DIR/desktop/one.json"
    chmod a-w "$BORG_DIR"

    # STEP 1 (anti-vacuity guard): the human path really does splice the warning onto stdout.
    zsh "$BORG" link --porcelain > "${BATS_TEST_TMPDIR}/p.out" 2> "${BATS_TEST_TMPDIR}/p.err"
    run grep -c 'registry write blocked' "${BATS_TEST_TMPDIR}/p.out"
    [ "$status" -eq 0 ]
    [ "$output" -ge 1 ]

    # STEP 2: the overview --json shape stays clean JSON and the warning lands on stderr instead.
    zsh "$BORG" link --json > "${BATS_TEST_TMPDIR}/j.out" 2> "${BATS_TEST_TMPDIR}/j.err"
    [ -s "${BATS_TEST_TMPDIR}/j.out" ]
    run bash -c "jq -e '.projects and .generated_at' < '${BATS_TEST_TMPDIR}/j.out'"
    [ "$status" -eq 0 ]
    run grep -c 'registry write blocked' "${BATS_TEST_TMPDIR}/j.out"
    [ "$output" -eq 0 ]
    run grep -c 'registry write blocked' "${BATS_TEST_TMPDIR}/j.err"
    [ "$output" -ge 1 ]

    # STEP 3: the desktop pre-pass is gated off the focus shape, so no warning appears at all.
    zsh "$BORG" link --json delta > "${BATS_TEST_TMPDIR}/f.out" 2> "${BATS_TEST_TMPDIR}/f.err"
    run grep -c 'registry write blocked' "${BATS_TEST_TMPDIR}/f.err"
    [ "$output" -eq 0 ]
    run bash -c "jq -e '.focus.name' < '${BATS_TEST_TMPDIR}/f.out'"
    [ "$status" -eq 0 ]

    chmod u+w "$BORG_DIR"
}

@test "contract: link --json <repository> adds a focus block and leaves the deep dive alone" {
    _link_setup_deep

    run bash -c "zsh '$BORG' link --json delta | jq -r '.focus.name'"
    [ "$status" -eq 0 ]
    [ "$output" = "delta" ]

    run bash -c "zsh '$BORG' link --json delta | jq -r '.focus.plan.met'"
    [ "$status" -eq 0 ]
    [ "$output" = "1" ]

    run bash -c "zsh '$BORG' link --json delta | jq -r '.focus.plan.total'"
    [ "$status" -eq 0 ]
    [ "$output" = "3" ]

    run bash -c "zsh '$BORG' link --json delta | jq -r '.focus.checkpoints | length'"
    [ "$status" -eq 0 ]
    [ "$output" = "3" ]

    run bash -c "zsh '$BORG' link --json delta | jq -r '.focus.checkpoints[0]'"
    [ "$status" -eq 0 ]
    [ "$output" = "2026-08-05-1000.md" ]

    run bash -c "zsh '$BORG' link --json delta | jq -r '.focus.directives | length'"
    [ "$status" -eq 0 ]
    [ "$output" = "2" ]
}

@test "contract: link --json --refresh keeps cmd_scan's info lines off stdout" {
    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle","summary":"Solo."}}}' \
        > "$BORG_REGISTRY"

    zsh "$BORG" link --json --refresh > "${BATS_TEST_TMPDIR}/r.out" 2> "${BATS_TEST_TMPDIR}/r.err"
    run bash -c "jq -e '.projects and .generated_at' < '${BATS_TEST_TMPDIR}/r.out'"
    [ "$status" -eq 0 ]

    local word
    for word in Scanning Refreshing 'summary updated'; do
        run grep -c "$word" "${BATS_TEST_TMPDIR}/r.out"
        [ "$output" -eq 0 ]
    done
}

@test "contract: link --json dies on an unknown repository with empty stdout" {
    printf '%s' '{"repositories":{}}' > "$BORG_REGISTRY"

    run bash -c "zsh '$BORG' link --json ghost > '${BATS_TEST_TMPDIR}/o' 2> '${BATS_TEST_TMPDIR}/e'"
    [ "$status" -eq 1 ]
    [ ! -s "${BATS_TEST_TMPDIR}/o" ]
    run grep -c 'not in registry' "${BATS_TEST_TMPDIR}/e"
    [ "$output" -ge 1 ]
}

@test "contract: the link --json arm dispatches through the python3 config wrapper" {
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export ENVDUMP="${BATS_TEST_TMPDIR}/link-child-env.txt"
    cat > "$MOCK_BIN/python3" <<'EOF'
#!/usr/bin/env bash
env > "$ENVDUMP"
exit 0
EOF
    chmod +x "$MOCK_BIN/python3"

    run zsh "$BORG" link --json
    [ "$status" -eq 0 ]
    [ -f "$ENVDUMP" ]

    local var
    for var in BORG_DIR BORG_REGISTRY BORG_MAX_ACTIVE BORG_REAP_STALE_HOURS BORG_TMUX_SESSION \
               BORG_ORCHESTRATOR_ROOT BORG_CORTEX_WAKES BORG_NO_REAP PYTHONPATH; do
        run grep -c "^${var}=" "$ENVDUMP"
        [ "$status" -eq 0 ]
        [ "$output" -ge 1 ]
    done
}

@test "contract: link without --json still routes to the zsh renderer (the four goldens, unmodified)" {
    # Regression gate for Phase 2: the four EXISTING golden assertions, run again explicitly, must
    # still pass byte-for-byte with zero edits to this file's earlier golden tests.
    _link_setup_porcelain
    _assert_link_golden link-porcelain link --porcelain

    _link_mock_tmux $'bravo\ncharlie'
    _link_registry_overview
    _link_build_overview_ws
    _assert_link_golden link-overview link

    _link_mock_tmux $'bravo\ncharlie'
    _link_registry_overview
    _link_build_overview_ws
    _assert_link_golden link-overview-all link --all

    _link_setup_deep
    _assert_link_golden link-deep link delta
}

# ── Phase 3 entry gate ───────────────────────────────────────────────────────
#
# Three tests closing gaps a post-merge depth audit measured on the merged Phase 2 code (#134). See
# PROJECT_PLAN.md, "Phase 3 entry gate", for the full evidence for each. This file may only be
# APPENDED to (A4) -- nothing above this marker was touched to add these.

# Test 1 (part 2/2 -- part 1/2 is the parametrized pytest boundary assert in
# borg_core/link/test_core.py). The pytest half pins core.capacity() directly; this half proves the
# same boundary is reachable end to end through the real CLI on the --json path, which is what a
# user/skill actually observes. `_link_registry_busy` gives 4 active-or-waiting repositories with live
# tmux windows (so none are reaped out from under the count), matching borg.zsh:408's semantics
# `(( active_count > BORG_MAX_ACTIVE ))`.
@test "contract: link --json reports capacity.over_limit on the strict > boundary" {
    _link_registry_busy

    run bash -c "env BORG_MAX_ACTIVE=4 zsh '$BORG' link --json | jq -r '.capacity.over_limit'"
    [ "$status" -eq 0 ]
    [ "$output" = "false" ]

    run bash -c "env BORG_MAX_ACTIVE=3 zsh '$BORG' link --json | jq -r '.capacity.over_limit'"
    [ "$status" -eq 0 ]
    [ "$output" = "true" ]
}

# Test 2. `.order` (the JSON/core.py path) and column 1 of a LIVE `link --porcelain` render (the
# zsh/jq path, borg.zsh:299-310) must agree on display order for the SAME fixture -- the exact
# fixture and exact command (`_link_setup_porcelain` + `link --porcelain`) that produces
# tests/fixtures/link/link-porcelain.golden. Deliberately NOT read from the frozen golden file: that
# static text only changes on a deliberate `BORG_UPDATE_GOLDEN=1` regeneration, so it cannot observe
# a mutation to the zsh/jq ranking table -- only a live re-render can. Neither side here is a
# hand-typed literal; both are read from a live command, which is what makes this catch BOTH
# directions: a `core.py` rank swap (breaks the json side vs. the still-correct zsh side) and a
# `borg.zsh` jq rank swap (breaks the zsh side vs. the still-correct json side).
#
# `jq -r '.order | join(",")'` and `awk`/`paste` over the porcelain output both fully drain their
# input -- no `head`/`grep -q` early close -- so this does not hit the zsh-EPIPE-under-bats-`run`
# trap documented at the top of this file.
@test "contract: link --json .order agrees with a live link --porcelain column-1 order" {
    _link_setup_porcelain

    local zsh_order json_order
    run bash -c "zsh '$BORG' link --porcelain | awk -F'\t' '{ print \$1 }' | paste -sd, -"
    [ "$status" -eq 0 ]
    zsh_order="$output"
    [ -n "$zsh_order" ]

    run bash -c "zsh '$BORG' link --json | jq -r '.order | join(\",\")'"
    [ "$status" -eq 0 ]
    json_order="$output"
    [ -n "$json_order" ]

    [ "$zsh_order" = "$json_order" ]
}

# Test 3. `status` is the field this tool exists to report. REWRITTEN in derive-dont-store S1: it used to
# assert the reap overlay downgraded `stale1` and that BORG_NO_REAP restored the stored `active`. Status is
# now DERIVED from the panes, so no stored word survives a dead session and the reaper's kill switch has
# nothing on the read path to switch off: with no live agent pane `stale1` is idle either way, and the
# same row with a `claude` pane in its directory is active. End to end through a real borg_core execution.
@test "contract: link --json derives a dead session's active to idle, BORG_NO_REAP or not, and a live pane keeps it" {
    _link_mock_tmux ""
    local dir="${BATS_TEST_TMPDIR}/ws/stale1"
    mkdir -p "$dir"
    printf '{"repositories":{"stale1":{"path":"%s","source":"cli","status":"active"}}}' "$dir" > "$BORG_REGISTRY"

    run bash -c "zsh '$BORG' link --json | jq -r '.projects.stale1.status'"
    [ "$status" -eq 0 ]
    [ "$output" = "idle" ]

    run bash -c "env BORG_NO_REAP=1 zsh '$BORG' link --json | jq -r '.projects.stale1.status'"
    [ "$status" -eq 0 ]
    [ "$output" = "idle" ]

    export TMUX_MOCK_PANES=$'claude\t'"$dir"
    run bash -c "zsh '$BORG' link --json | jq -r '.projects.stale1.status'"
    [ "$status" -eq 0 ]
    [ "$output" = "active" ]
}

# ── Phase 3 (A4+A5) verification ────────────────────────────────────────────
#
# A5's original verify ("grep -c 'cmd_link' borg.zsh returns 0") is the weakest possible form of its
# own criterion: satisfiable while 8 of 9 functions linger as orphaned dead code, satisfiable by a
# pure rename, three of its six matches were COMMENTS (so it can go red on prose after a perfect
# deletion, or green by editing prose while code survives), and `grep -c` EXITS 1 on a zero count --
# as literally written it signals failure exactly when it passes. These three tests replace it.

# Check 1: definition-anchored, repo-wide absence. Catches a rename or a relocation grep alone would
# miss if it only scanned for the bare string "cmd_link".
@test "contract: the nine deleted link helpers are absent as function definitions repo-wide" {
    run bash -c "grep -rnE '^[[:space:]]*(function[[:space:]]+)?(cmd_link|_borg_link_porcelain|_borg_link_overview|_borg_link_deep|_borg_cortex_pending|_borg_cortex_countdown|_borg_collect_all_directives|_borg_collect_all_assimilated|_borg_read_assimilated)[[:space:]]*\\(\\)' '$BORG_HOME/borg.zsh' '$BORG_HOME'/lib/*.zsh"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

# Check 2: runtime absence via `whence -w`, which catches a helper relocated into lib/*.zsh (sourced
# by glob) or defined via eval -- grep on borg.zsh alone cannot see either. The SAME test asserts the
# positive half: _borg_read_directives and cmd_ls must SURVIVE (cmd_next:1106 still calls
# _borg_read_directives). Verified on the pre-flip tree to print "STILL DEFINED" for 9/9; this must be
# green only after a real deletion. `cmd_watch` MOVED from the survivor list to the deleted one on
# 2026-08-27 — zero typed invocations in six months, see
# docs/plans/directives/2026-08-27-retire-unused-link-surfaces.md.
@test "contract: the nine deleted link helpers are undefined at runtime, and their survivors are not" {
    run zsh -c "set -- help; source '$BORG_HOME/borg.zsh' >/dev/null 2>&1
        for f in cmd_link _borg_link_porcelain _borg_link_overview _borg_link_deep \
                 _borg_cortex_pending _borg_cortex_countdown _borg_collect_all_directives \
                 _borg_collect_all_assimilated _borg_read_assimilated cmd_watch; do
            whence -w \$f >/dev/null 2>&1 && { print -r -- \"STILL DEFINED: \$f\"; exit 1; }
        done
        for f in _borg_read_directives cmd_ls; do
            whence -w \$f >/dev/null 2>&1 || { print -r -- \"MISSING: \$f\"; exit 1; }
        done
        exit 0"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# Check 3: positive non-vacuity. The only one of the three that proves the renderer actually MOVED
# rather than being renamed, re-pointed, or left behind a surviving zsh fallback. Injects a python3
# that exits non-zero via BORG_PATH_PREFIX (the same mock-binary seam used throughout this file — see
# "next on an empty registry says all clear and exits 0", which mocks tmux the same way; the case
# this used to cite, "watch dispatches into the live-refresh loop", went away with `cmd_watch`) and asserts all
# three human modes fail. On the pre-flip tree (zero python3 dependency in any human mode) this was
# RED; it can only pass after a real flip with no zsh renderer left standing behind the dispatch.
@test "contract: all three human link modes fail when python3 is unavailable" {
    _link_mock_tmux ""
    printf '%s' '{"repositories":{"solo":{"path":null,"source":"cli","status":"idle","summary":"Solo."}}}' \
        > "$BORG_REGISTRY"
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    cat > "$MOCK_BIN/python3" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$MOCK_BIN/python3"

    run_zsh_borg link
    [ "$status" -ne 0 ]

    run_zsh_borg link --porcelain
    [ "$status" -ne 0 ]

    run_zsh_borg link solo
    [ "$status" -ne 0 ]
}

# The fzf split-brain tripwire. After the flip, cmd_ls (borg.zsh:539-551 in the pre-flip numbering)
# is the LAST surviving zsh copy of a sort whose authority now lives in core.order_repositories. All
# three jq copies were byte-identical before the deletion, so there is no disagreement on flip day --
# this is the tripwire for the day someone changes one sort and not the other.
@test "contract: cmd_ls --porcelain column 1 still agrees with link --json .order after the flip" {
    _link_setup_porcelain

    run bash -c "zsh -c \"set -- help; source '$BORG' >/dev/null 2>&1; cmd_ls --porcelain\" | awk -F'\t' '{ print \$1 }' | paste -sd, -"
    [ "$status" -eq 0 ]
    local ls_order="$output"
    [ -n "$ls_order" ]

    run bash -c "zsh '$BORG' link --json | jq -r '.order | join(\",\")'"
    [ "$status" -eq 0 ]
    [ "$output" = "$ls_order" ]
}

# ── recon adapter: credentials must never reach item refs ────────────────────────────────────────
# Found 2026-08-14 running the pipeline end to end on live data for the first time. The adapter
# derived $REPO by stripping two exact prefixes (`git@github.com:` and `https://github.com/`). A
# remote of the form https://x-access-token:<token>@github.com/owner/repo.git matches NEITHER, so the
# whole URL -- including a live gho_ credential -- became $REPO and flowed into every item's `ref`,
# and from there into the (since retired) merge-tree board's data.json, story.json, and rendered HTML.
#
# These extract the REAL sed expression from the shipped adapter and run it, rather than testing a
# copied-out duplicate that could drift from the file it is meant to guard.

_repo_norm() {
    local url="$1" expr
    expr=$(grep -E '^\s*REPO="\$\(printf' "${BATS_TEST_DIRNAME}/../lib/recon/adapters/recon-adapter-github" \
        | sed -E "s/.*sed -E '([^']*)'.*/\1/")
    [ -n "$expr" ] || return 1
    printf '%s' "$url" | sed -E "$expr"
}

@test "recon adapter: a credentialed remote never leaks into the repo name" {
    run _repo_norm "https://x-access-token:gho_EXAMPLETOKEN123456789@github.com/owner/repo.git"
    [ "$status" -eq 0 ]
    [ "$output" = "owner/repo" ]
    [[ "$output" != *"gho_"* ]] || false
    [[ "$output" != *"@"* ]] || false
}

@test "recon adapter: basic-auth credentials in a remote are stripped too" {
    run _repo_norm "https://user:hunter2@github.com/owner/repo.git"
    [ "$output" = "owner/repo" ]
    [[ "$output" != *"hunter2"* ]] || false
}

@test "recon adapter: ordinary ssh and https remotes still normalize correctly" {
    run _repo_norm "git@github.com:owner/repo.git"
    [ "$output" = "owner/repo" ]
    run _repo_norm "https://github.com/owner/repo.git"
    [ "$output" = "owner/repo" ]
    run _repo_norm "ssh://git@github.com/owner/repo.git"
    [ "$output" = "owner/repo" ]
}

# ── guards: borg stack arg handling (opus round-2 findings 3-5, round-3 finding 3) ─────────────────
# These bugs are the class only execution catches: zsh hard-errors a bare `shift` at $#==0 (bash
# does not), and set -e turns that into a silent death. Same blind-spot shape as the BORG_REGISTRY
# inheritance bug — reading the code proved nothing until a test ran it. They were written against
# `borg chain`; the contract step of the chain -> stack rename moved each one onto `borg stack`.

@test "contract: --recon outside plan dies named, not via argparse exit 2" {
    echo '{"repositories": {}}' > "$BORG_REGISTRY"
    run zsh -c "'$BORG' stack list --recon /tmp/x.json"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--recon is only valid with 'plan'"* ]] || false
}

@test "contract: a trailing valueless --stacks-dir dies named, not via a shift crash" {
    run zsh -c "'$BORG' stack plan --stacks-dir"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--stacks-dir needs a path"* ]] || false
    [[ "$output" != *"shift count"* ]] || false
}

# ── borg stack: the chain -> stack rename ────────────────────────────────────────────────────────
# `borg stack` is the verb. `borg chain` and `borg program` are dispatch arms that DIE pointing at it
# (the CONTRACT step), and `<repository>/.borg/chains/` is no longer read. The first cases mirror what
# the `borg chain` cases pinned before the contract, now on `borg stack`.
# docs/plans/assimilated/2026-10-13-chain-to-stack-rename.md, sections (a) and (c).

@test "contract: argless 'borg stack' reaches the list default instead of a shift crash" {
    echo '{"repositories": {"p": {"path": "'"$BATS_TEST_TMPDIR"'/proj"}}}' > "$BORG_REGISTRY"
    mkdir -p "$BATS_TEST_TMPDIR/proj"
    run zsh -c "'$BORG' stack"
    [ "$status" -eq 0 ]
    [[ "$output" == *"0 stack(s)"* ]] || false
}

@test "contract: 'borg stack list' sweeps a registry manifest end to end" {
    mkdir -p "$BATS_TEST_TMPDIR/proj/.stacks"
    echo '{"repositories": {"p": {"path": "'"$BATS_TEST_TMPDIR"'/proj"}}}' > "$BORG_REGISTRY"
    echo '{"program": "auth", "rows": [{"order": "1", "ref": "o/r#1"}]}' \
        > "$BATS_TEST_TMPDIR/proj/.stacks/auth.json"
    run zsh -c "'$BORG' stack list"
    [ "$status" -eq 0 ]
    [[ "$output" == *"auth: 1 row(s)"* ]] || false
}

@test "contract: an unknown stack action prints usage including --recon" {
    run zsh -c "'$BORG' stack bogus"
    [ "$status" -ne 0 ]
    [[ "$output" == *"list|plan|sync"* ]] || false
    [[ "$output" == *"--recon"* ]] || false
}

@test "contract: a manifest only under .borg/chains renders nowhere and borg stack names the repository and borg stack migrate" {
    mkdir -p "$BATS_TEST_TMPDIR/proj/.borg/chains"
    echo '{"repositories": {"p": {"path": "'"$BATS_TEST_TMPDIR"'/proj"}}}' > "$BORG_REGISTRY"
    echo '{"program": "auth", "rows": [{"order": "1", "ref": "o/r#1"}]}' \
        > "$BATS_TEST_TMPDIR/proj/.borg/chains/auth.json"
    run zsh -c "'$BORG' stack list"
    [ "$status" -eq 0 ]
    [[ "$output" != *"auth: 1 row(s)"* ]] || false
    [[ "$output" == *"0 stack(s)"* ]] || false
    [[ "$output" == *"$BATS_TEST_TMPDIR/proj"* ]] || false
    [[ "$output" == *"borg stack migrate"* ]] || false
}

@test "contract: borg link names the repository and borg stack migrate for a manifest only under .borg/chains" {
    mkdir -p "$BATS_TEST_TMPDIR/proj/.borg/chains"
    echo '{"repositories": {"p": {"path": "'"$BATS_TEST_TMPDIR"'/proj"}}}' > "$BORG_REGISTRY"
    echo '{"program": "auth", "rows": [{"order": "1", "ref": "o/r#1"}]}' \
        > "$BATS_TEST_TMPDIR/proj/.borg/chains/auth.json"
    run zsh -c "'$BORG' link --local --overview --json"
    [ "$status" -eq 0 ]
    run jq -r '.grid.warnings[]' <<<"$output"
    [[ "$output" == *"$BATS_TEST_TMPDIR/proj"* ]] || false
    [[ "$output" == *"borg stack migrate"* ]] || false
    run zsh -c "'$BORG' link --local --overview --full"
    [ "$status" -eq 0 ]
    [[ "$output" == *"STACKS"* ]] || false
    [[ "$output" == *"borg stack migrate"* ]] || false
    [[ "$output" != *"no stack manifests in the registry yet"* ]] || false
}

@test "contract: --stacks-dir is the manifests-dir flag, and its refusal names it" {
    mkdir -p "$BATS_TEST_TMPDIR/proj/.stacks"
    echo '{"program": "auth", "rows": [{"order": "1", "ref": "o/r#1"}]}' \
        > "$BATS_TEST_TMPDIR/proj/.stacks/auth.json"
    run zsh -c "'$BORG' stack list --stacks-dir '$BATS_TEST_TMPDIR/proj'"
    [ "$status" -eq 0 ]
    [[ "$output" == *"auth: 1 row(s)"* ]] || false
    run zsh -c "'$BORG' stack plan --stacks-dir"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--stacks-dir needs a path"* ]] || false
}

@test "contract: borg help lists stack in COMMANDS where chain was, and no longer lists chain there" {
    run bash -c "zsh '$BORG' help | awk '/^  COMMANDS\$/{f=1;next} f && /^  [A-Z]/{f=0} f && /^    [a-z]/{print \$1}'"
    [ "$status" -eq 0 ]
    [[ "$output" == *stack* ]] || false
    [[ "$output" != *chain* ]] || false
}

# ── borg stack migrate: the chain -> stack rename, MIGRATE step (b1) ─────────────────────────────
# `migrate` is an ACTION of `borg stack`, not a COMMANDS entry, so the pinned count above stays put. The
# decisions live in borg_core/manifest/migrate*.py and are tested there over real git repositories; these
# cases pin the zsh arm: that it reaches the module, hands it the registry and its flags, and returns its
# exit status. Every repository here is a throwaway under BATS_TEST_TMPDIR, reached through the sandboxed
# registry; nothing touches a real one.

# A real repository: one tracked manifest, one git-ignored one, a carve-out like this repository's own.
_migrate_repo() {
    local repo="$BATS_TEST_TMPDIR/$1"
    mkdir -p "$repo/.borg/chains"
    git -C "$repo" init -q
    printf '.borg/*\n!.borg/chains/\n.borg/chains/hidden.json\n' > "$repo/.gitignore"
    echo '{"program": "tracked", "rows": [{"order": "1", "ref": "o/r#1"}]}' > "$repo/.borg/chains/tracked.json"
    git -C "$repo" add -A
    git -C "$repo" commit -q -m init
    echo '{"program": "hidden", "rows": []}' > "$repo/.borg/chains/hidden.json"
    echo '{"repositories": {"'"$1"'": {"path": "'"$repo"'"}}}' > "$BORG_REGISTRY"
}

@test "contract: borg stack migrate --dry-run prints the plan and writes nothing" {
    _migrate_repo alpha
    before="$(git -C "$BATS_TEST_TMPDIR/alpha" status --porcelain --ignored)"
    run zsh -c "'$BORG' stack migrate --dry-run"
    [ "$status" -eq 0 ]
    [[ "$output" == *"would git mv: .borg/chains/tracked.json -> .stacks/tracked.json"* ]] || false
    [[ "$output" == *"would track: .stacks/hidden.json (was ignored)"* ]] || false
    [ ! -e "$BATS_TEST_TMPDIR/alpha/.stacks" ]
    [ "$(git -C "$BATS_TEST_TMPDIR/alpha" status --porcelain --ignored)" = "$before" ]
}

@test "contract: borg stack migrate moves, stages, names what became tracked, and never commits" {
    _migrate_repo alpha
    head="$(git -C "$BATS_TEST_TMPDIR/alpha" rev-parse HEAD)"
    run zsh -c "'$BORG' stack migrate"
    [ "$status" -eq 0 ]
    [[ "$output" == *"now tracked: .stacks/hidden.json (was ignored)"* ]] || false
    [ -f "$BATS_TEST_TMPDIR/alpha/.stacks/tracked.json" ]
    [ -f "$BATS_TEST_TMPDIR/alpha/.stacks/hidden.json" ]
    [ ! -e "$BATS_TEST_TMPDIR/alpha/.borg/chains/tracked.json" ]
    run git -C "$BATS_TEST_TMPDIR/alpha" diff --cached --name-only
    [[ "$output" == *".stacks/hidden.json"* ]] || false
    [ "$(git -C "$BATS_TEST_TMPDIR/alpha" rev-parse HEAD)" = "$head" ]
    run zsh -c "'$BORG' stack migrate"
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to migrate"* ]] || false
}

@test "contract: borg stack migrate skips a repository with uncommitted manifest changes and exits non-zero" {
    _migrate_repo alpha
    echo '{"edited": true}' > "$BATS_TEST_TMPDIR/alpha/.borg/chains/tracked.json"
    run zsh -c "'$BORG' stack migrate"
    [ "$status" -ne 0 ]
    [[ "$output" == *"skipped: $BATS_TEST_TMPDIR/alpha: uncommitted changes"* ]] || false
    [[ "$output" == *"skipped or refused"* ]] || false
    [ -f "$BATS_TEST_TMPDIR/alpha/.borg/chains/tracked.json" ]
    [ ! -e "$BATS_TEST_TMPDIR/alpha/.stacks" ]
}

@test "contract: borg stack migrate refuses a repository whose ignore rules would ignore .stacks/" {
    _migrate_repo alpha
    echo '.stacks/' >> "$BATS_TEST_TMPDIR/alpha/.gitignore"
    git -C "$BATS_TEST_TMPDIR/alpha" add .gitignore
    git -C "$BATS_TEST_TMPDIR/alpha" commit -q -m ignore-stacks
    run zsh -c "'$BORG' stack migrate"
    [ "$status" -ne 0 ]
    [[ "$output" == *"refused: $BATS_TEST_TMPDIR/alpha: git ignores .stacks/"* ]] || false
    [ ! -e "$BATS_TEST_TMPDIR/alpha/.stacks" ]
}

@test "contract: borg stack migrate takes a registry name and migrates that repository alone" {
    _migrate_repo alpha
    _migrate_repo beta
    echo '{"repositories": {"alpha": {"path": "'"$BATS_TEST_TMPDIR"'/alpha"}, "beta": {"path": "'"$BATS_TEST_TMPDIR"'/beta"}}}' > "$BORG_REGISTRY"
    run zsh -c "'$BORG' stack migrate beta"
    [ "$status" -eq 0 ]
    [ -f "$BATS_TEST_TMPDIR/beta/.stacks/tracked.json" ]
    [ -f "$BATS_TEST_TMPDIR/alpha/.borg/chains/tracked.json" ]
    run zsh -c "'$BORG' stack migrate no-such-repository"
    [ "$status" -ne 0 ]
    [[ "$output" == *"no repository named 'no-such-repository'"* ]] || false
}

@test "contract: migrate is an action of borg stack, not a COMMANDS entry, and the usage names it" {
    run bash -c "zsh '$BORG' help | awk '/^  COMMANDS\$/{f=1;next} f && /^  [A-Z]/{f=0} f && /^    [a-z]/{print \$1}'"
    [ "$status" -eq 0 ]
    [[ "$output" != *migrate* ]] || false
    run zsh -c "'$BORG' stack bogus"
    [ "$status" -ne 0 ]
    [[ "$output" == *"borg stack migrate [--dry-run] [<repository>]"* ]] || false
}

# The rename is only safe if the old name still answers. A user with `borg program` in muscle memory
# or in a script must get a pointer, not `unknown command` — and the pointer must carry the args, or
# it sends them back to a bare verb they then have to re-type.
@test "contract: 'borg program' is renamed, not removed, and forwards its args (AC7)" {
    run zsh -c "'$BORG' program list"
    [ "$status" -ne 0 ]
    [[ "$output" == *"renamed to 'borg stack'"* ]] || false
    [[ "$output" == *"Run: borg stack list"* ]] || false
    [[ "$output" != *"borg chain"* ]] || false
    [[ "$output" != *"unknown command"* ]] || false
}

# The same pointer for `borg chain`, in the same pattern, for EVERY argument shape the arm used to
# forward: bare (the old list default), an action, --help and migrate. Each dies non-zero, names
# `borg stack`, carries its arguments, and never reaches the coordinator (no "stack(s)" document).
@test "contract: 'borg chain' is renamed, not removed, and points at borg stack for every argument shape" {
    run zsh -c "'$BORG' chain"
    [ "$status" -ne 0 ]
    [[ "$output" == *"'borg chain' was renamed to 'borg stack'"* ]] || false
    [[ "$output" == *"Run: borg stack"* ]] || false
    [[ "$output" != *"stack(s)"* ]] || false
    [[ "$output" != *"unknown command"* ]] || false

    run zsh -c "'$BORG' chain list"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Run: borg stack list"* ]] || false

    run zsh -c "'$BORG' chain bogus"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Run: borg stack bogus"* ]] || false

    run zsh -c "'$BORG' chain --help"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Run: borg stack --help"* ]] || false

    run zsh -c "'$BORG' chain migrate --dry-run"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Run: borg stack migrate --dry-run"* ]] || false
}

@test "contract: 'borg chain' does not read a registry manifest it used to sweep" {
    mkdir -p "$BATS_TEST_TMPDIR/proj/.stacks"
    echo '{"repositories": {"p": {"path": "'"$BATS_TEST_TMPDIR"'/proj"}}}' > "$BORG_REGISTRY"
    echo '{"program": "auth", "rows": [{"order": "1", "ref": "o/r#1"}]}' \
        > "$BATS_TEST_TMPDIR/proj/.stacks/auth.json"
    run zsh -c "'$BORG' chain list"
    [ "$status" -ne 0 ]
    [[ "$output" != *"auth: 1 row(s)"* ]] || false
    run zsh -c "'$BORG' stack list"
    [ "$status" -eq 0 ]
    [[ "$output" == *"auth: 1 row(s)"* ]] || false
}

@test "contract: borg help names chain in REMOVED, points the program entry at borg stack, and lists neither in COMMANDS" {
    run zsh "$BORG" help
    [ "$status" -eq 0 ]
    removed="$(printf '%s\n' "$output" | awk '/^  REMOVED$/{f=1;next} f && /^  [A-Z]/{f=0} f')"
    [[ "$removed" == *"chain renamed to stack"* ]] || false
    [[ "$removed" != *"Run: borg chain"* ]] || false
    [[ "$output" != *"Run: borg chain"* ]] || false
    commands="$(printf '%s\n' "$output" | awk '/^  COMMANDS$/{f=1;next} f && /^  [A-Z]/{f=0} f && /^    [a-z]/{print $1}')"
    [[ "$commands" == *stack* ]] || false
    [[ "$commands" != *chain* ]] || false
    [[ "$commands" != *program* ]] || false
}

# ── scope + --local (S1) ─────────────────────────────────────────────────────
#
# Every case here traces to a defect the blind adversarial review found in the first-pass design of
# the one-front-door work; see docs/plans/directives/2026-08-25-link-front-door-hardened-spec.md.

_scope_two_repos() {
    mkdir -p "${BATS_TEST_TMPDIR}/ws/alpha" "${BATS_TEST_TMPDIR}/ws/beta"
    cat > "$BORG_REGISTRY" <<JSON
{"repositories": {
  "alpha": {"path": "${BATS_TEST_TMPDIR}/ws/alpha", "status": "idle"},
  "beta":  {"path": "${BATS_TEST_TMPDIR}/ws/beta",  "status": "idle"}
}}
JSON
}

@test "contract: _borg_py forwards BORG_ORCHESTRATOR_ROOT from a NON-exported config value" {
    # THE INHERITANCE PROBE, and it must never put the variable in the environment.
    #
    # An earlier version of this test used `env BORG_ORCHESTRATOR_ROOT=... zsh "$BORG" ...` and was
    # WORTHLESS: zsh preserves the export attribute across borg.zsh:23's bare reassignment
    # (`FOO="${FOO:-default}"` keeps the export bit), so the child inherited the value whether or
    # not _borg_py named it. Deleting the _borg_py line left that test green -- verified by
    # mutation. It was the exact `test supplies the derived value` shape its own comment claimed to
    # be avoiding, which is why this file now uses config.zsh instead.
    #
    # config.zsh is sourced at borg.zsh:41, AFTER line 23's default, and assigns a PLAIN shell
    # variable with no export. The child therefore sees it ONLY if _borg_py forwards it by name.
    # Set the root to the repository's own path, where forwarded and defaulted disagree:
    #   forwarded  => cwd == root exactly    => "orchestrator"
    #   dropped    => Python defaults ~/dev  => cwd prefix-matches the registry => "repository"
    _scope_two_repos
    echo "BORG_ORCHESTRATOR_ROOT=\"${BATS_TEST_TMPDIR}/ws/alpha\"" > "$BORG_DIR/config.zsh"
    cd "${BATS_TEST_TMPDIR}/ws/alpha"
    run zsh "$BORG" link --json
    [ "$status" -eq 0 ]
    run bash -c "printf '%s' '$output' | jq -r '.scope.kind'"
    [ "$output" = "orchestrator" ]
}

@test "contract: link --json resolves scope to the repository containing cwd" {
    _scope_two_repos
    cd "${BATS_TEST_TMPDIR}/ws/beta"
    run env BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/ws" zsh "$BORG" link --json
    [ "$status" -eq 0 ]
    run bash -c "printf '%s' '$output' | jq -r '.scope.kind + \":\" + .scope.repository'"
    [ "$output" = "repository:beta" ]
}

@test "contract: an explicit repository dominates cwd when resolving scope" {
    # B3, found independently by all three reviewers. Standing in alpha and asking for beta must
    # scope to BETA -- otherwise beta's header renders alpha's facts, a wrong answer not a missing
    # one. Every scripted caller passes a name from a fixed cwd (drone.zsh:964, borg.zsh:266).
    _scope_two_repos
    cd "${BATS_TEST_TMPDIR}/ws/alpha"
    run env BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/ws" zsh "$BORG" link --json beta
    [ "$status" -eq 0 ]
    run bash -c "printf '%s' '$output' | jq -r '.scope.repository + \"/\" + .focus.name'"
    [ "$output" = "beta/beta" ]
}

@test "contract: --local reaches the document through the dispatcher" {
    # The lenient `-*)` arm in _borg_link_dispatch silently swallows unknown flags and exits 0, so a
    # half-wired --local fails OPEN: the caller believes it opted down and the expensive path runs
    # anyway. This pins that the flag is actually matched and forwarded, not eaten.
    _scope_two_repos
    cd "${BATS_TEST_TMPDIR}/ws/alpha"
    run env BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/ws" zsh "$BORG" link --json --local
    [ "$status" -eq 0 ]
    run bash -c "printf '%s' '$output' | jq -r '.scope.local'"
    [ "$output" = "true" ]
}

@test "contract: --local defaults to false on the --json arm" {
    _scope_two_repos
    cd "${BATS_TEST_TMPDIR}/ws/alpha"
    run env BORG_ORCHESTRATOR_ROOT="${BATS_TEST_TMPDIR}/ws" zsh "$BORG" link --json
    run bash -c "printf '%s' '$output' | jq -r '.scope.local'"
    [ "$output" = "false" ]
}

@test "contract: --local is forwarded on the DEEP and OVERVIEW arms, asserted on the child's argv" {
    # The two arms this pins, and who still reaches them. ALL THREE CALL SITES THIS COMMENT USED TO
    # NAME — the fzf preview, `drone status` and `cmd_watch` — were retired on 2026-08-27, and they
    # are not being replaced with invented ones; these are the consumers that actually survive:
    #   bare positional -> DEEP. Every `borg link <repository>` routes through borg.zsh's positional
    #     arm — the same arm B16 keeps `--deep` in the parser for.
    #   `--local`, no repository -> OVERVIEW. `skills/borg-switch/SKILL.md` runs `borg link --local
    #     --all` before a switch prompt, and says in as many words that `--local` is mandatory there.
    # The wire matters regardless of who is on it: a `--local` the dispatcher drops fails OPEN — the
    # caller believes it opted out of the network and silently pays for the sweep anyway.
    #
    # This MUST assert argv, not the emitted document. An earlier version ran `link --json --local
    # beta` and claimed deep-arm coverage, but dispatch precedence is json > porcelain > deep, so it
    # returned from the --json block and never executed the deep arm at all. Deleting the deep arm's
    # forwarding line left the whole new test block green -- verified by mutation. The human renderer
    # reads only `focus` here (`render.deep`, named in the original wording, was deleted by AC2), so
    # `link beta` and `link --local beta` are byte-identical on stdout too: no
    # document-level or human-output assertion can ever pin this wire. Mock python3 and read "$@",
    # the same idiom as the config-surface test above.
    _scope_two_repos
    setup_mock_bin
    export BORG_PATH_PREFIX="$MOCK_BIN"
    export ARGVDUMP="${BATS_TEST_TMPDIR}/child-argv.txt"
    cat > "$MOCK_BIN/python3" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$ARGVDUMP"
exit 0
EOF
    chmod +x "$MOCK_BIN/python3"
    cd "${BATS_TEST_TMPDIR}/ws/alpha"

    run zsh "$BORG" link --local beta
    [ "$status" -eq 0 ]
    run cat "$ARGVDUMP"
    [[ "$output" == *"--deep"* ]] || false
    [[ "$output" == *"--local"* ]] || false
    [[ "$output" == *"-- beta"* ]] || false

    # ...and absent by default, so the assertion above is discriminating rather than always-true.
    run zsh "$BORG" link beta
    run cat "$ARGVDUMP"
    [[ "$output" == *"--deep"* ]] || false
    [[ "$output" != *"--local"* ]] || false

    run zsh "$BORG" link --local
    run cat "$ARGVDUMP"
    [[ "$output" == *"--local"* ]] || false

    run zsh "$BORG" link
    run cat "$ARGVDUMP"
    [[ "$output" != *"--local"* ]] || false
}

# ── printf, not echo, into jq (2026-08-31-printf-not-echo-into-jq) ───────────────────────────────
#
# zsh's builtin `echo` expands backslash escapes, so `echo "$json" | jq` re-injects a RAW 0x0A into
# a JSON string literal and jq refuses the whole document. Under borg.zsh's `set -e` the enclosing
# function then dies mid-way with nothing on stdout. All 33 sites in borg.zsh and 5 in
# lib/desktop.zsh now use `printf '%s'`, matching lib/registry.zsh's established spelling.
#
# THE FIXTURE MUST CARRY THE NEWLINE OR NEITHER CASE PROVES ANYTHING. A summary without one passes
# on `echo` and on `printf` alike, which is this repository's most-repeated test defect.

_printf_jq_registry() {   # $1: extra entry fields (e.g. a tmux_window), or empty
    cat > "$BORG_REGISTRY" <<EOF
{
  "repositories": {
    "alpha": {"path": null, "source": "cli", "status": "idle",
              "last_activity": "2026-08-01T10:00:00Z", "summary": "first line\nsecond line"$1}
  }
}
EOF
}

@test "contract: cmd_status renders a summary carrying an embedded newline instead of dying in jq" {
    # MUTATION-VERIFIED, not assumed: restoring `echo` on cmd_status's own `| jq` lines turns this
    # red with exit 5 and `jq: parse error: Invalid string: control characters from U+0000 through
    # U+001F must be escaped`. Measured before and after on this fixture.
    #
    # RE-POINTED when cmd_status stopped printing the registry's stored summary (it prints the newest
    # checkpoint's tl;dr, see tests/checkpoint_summary_readers.bats). The registry row KEEPS the newline
    # summary, so the entry cmd_status pipes through jq is exactly as hostile as before and the mutation
    # still bites; what it must render is now the checkpoint's line, and the stored one must not appear.
    _link_mock_tmux ""
    _printf_jq_registry ""
    mkdir -p "${BATS_TEST_TMPDIR}/alpha-ws/.borg/checkpoints"
    printf '**tl;dr** -- checkpoint line one\n' > "${BATS_TEST_TMPDIR}/alpha-ws/.borg/checkpoints/2026-10-01-0900.md"
    jq --arg p "${BATS_TEST_TMPDIR}/alpha-ws" '.repositories.alpha.path = $p' "$BORG_REGISTRY" > "${BORG_REGISTRY}.new"
    mv "${BORG_REGISTRY}.new" "$BORG_REGISTRY"

    run bash -c "zsh -c \"set -- help; source '$BORG' >/dev/null 2>&1; cmd_status alpha\" 2>&1"
    [ "$status" -eq 0 ] || { printf 'cmd_status exited %s\n%s\n' "$status" "$output" >&2; false; }
    [[ "$output" != *"parse error"* ]] || { printf 'jq still parsing echo output:\n%s\n' "$output" >&2; false; }
    [[ "$output" == *"checkpoint line one"* ]] || { printf 'no repository detail rendered:\n%s\n' "$output" >&2; false; }
    [[ "$output" != *"first line"* ]] || { printf 'stored summary rendered:\n%s\n' "$output" >&2; false; }
}

@test "contract: _borg_do_switch survives a newline summary on the NO-tmux_window fallback arm" {
    # THE CASE THAT WOULD HAVE CAUGHT THE SHIPPED DEFECT, and the unit case above would not have.
    # With no `tmux_window` the function falls through all four feeds to `warn` + `cmd_status` --
    # which carried the identical `echo ... | jq` and died there at exit 5. The earlier round fixed
    # only the picker, shipping a working picker whose selection crashed the switch.
    _link_mock_tmux ""
    _printf_jq_registry ""

    run bash -c "zsh -c \"set -- help; source '$BORG' >/dev/null 2>&1; _borg_do_switch alpha\" 2>&1"
    [ "$status" -eq 0 ] || { printf '_borg_do_switch exited %s\n%s\n' "$status" "$output" >&2; false; }
    [[ "$output" != *"parse error"* ]] || false
}

@test "contract: no live 'echo ... | jq' site survives in ANY zsh file" {
    # THE RATCHET SCANS EVERY ZSH FILE, not the two the original diff happened to touch. Scoping it
    # to borg.zsh and lib/desktop.zsh is what let `bin/borg-cortex-watch` keep three live sites
    # (lines 197/209/240) through a PR whose title said "all 38" -- and a jq parse failure there
    # kills the whole launchd sweep, with 240 aborting before its `_write_state`.
    #
    # A hand-maintained list of call sites is what went stale twice in this file already, so the
    # oracle is a regeneration over a glob rather than a list of names.
    local root="${BATS_TEST_DIRNAME}/.."
    local bad=""
    local f
    for f in "$root"/*.zsh "$root"/bin/* "$root"/lib/*.zsh; do
        [ -f "$f" ] || continue
        head -1 "$f" | grep -q "zsh" || [ "${f##*.}" = "zsh" ] || continue
        local n
        n=$(awk '/echo .*\| *jq/{ if ($0 !~ /^ *#/) c++} END{print c+0}' "$f")
        [ "$n" -eq 0 ] || bad="${bad} ${f##*/}:$n"
    done
    [ -z "$bad" ] || { echo "live echo|jq site(s):$bad"; false; }
}

@test "contract: the ratchet also refuses printf '%b', which restores the exact defect" {
    # `printf '%b'` expands backslash escapes exactly as zsh's `echo` does, so it would re-inject a
    # raw control character into the JSON and pass every test above. Named because a future edit
    # reaching for a printf variant is the likeliest way this defect comes back.
    local root="${BATS_TEST_DIRNAME}/.."
    local bad=""
    local f
    for f in "$root"/*.zsh "$root"/bin/* "$root"/lib/*.zsh; do
        [ -f "$f" ] || continue
        local n
        n=$(awk "/printf +['\"]%b['\"].*\\| *jq/{ if (\$0 !~ /^ *#/) c++} END{print c+0}" "$f")
        [ "$n" -eq 0 ] || bad="${bad} ${f##*/}:$n"
    done
    [ -z "$bad" ] || { echo "printf '%b' into jq restores the defect:$bad"; false; }
}

@test "contract: the retired --programs-dir spelling is refused by name, pointing at --stacks-dir" {
    # CONTRACT PHASE, PINNED AT THE CLI. `--programs-dir` and `--chains-dir` were accepted beside
    # `--stacks-dir` until step (c) of the chain -> stack rename. A caller's muscle memory, a
    # checkpoint, or a skill written last week still says them, and falling through to coordinator.py's
    # argparse would fail on an anonymous "unrecognized arguments" with no mention of the rename.
    #
    # MUTATION: restore `--programs-dir` to the `--stacks-dir` case arm and this goes red.
    run zsh -c "'$BORG' stack plan --programs-dir"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--programs-dir was renamed to --stacks-dir"* ]] || false
    [[ "$output" != *"shift count"* ]] || false
}

@test "contract: the refusal names the spelling the caller typed, and carries a path through" {
    # The refusal names the flag the user typed (`$1`), so a stale `--chains-dir <path>` is told its
    # replacement rather than "unrecognized arguments", with or without a value after it.
    run zsh -c "'$BORG' stack list --chains-dir '$BATS_TEST_TMPDIR/proj'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--chains-dir was renamed to --stacks-dir"* ]] || false
    run zsh -c "'$BORG' stack plan --chains-dir"
    [ "$status" -ne 0 ]
    [[ "$output" == *"--chains-dir was renamed to --stacks-dir"* ]] || false
}

# ── borg window ──────────────────────────────────────────────────────────────

@test "contract: window prints the effective name, sets a short one, and rejects with the reason" {
    printf '%s' '{"repositories":{"widget-factory":{"path":"/tmp/w"},"other":{"path":"/tmp/o","tmux_window":"wf"}}}' \
        > "$BORG_REGISTRY"

    run_zsh_borg window widget-factory
    [ "$status" -eq 0 ]
    [ "$output" = "widget-factory" ]

    run_zsh_borg window widget-factory widget
    [ "$status" -eq 0 ]
    [[ "$output" == *"widget"* ]] || false
    run jq -r '.repositories["widget-factory"].tmux_window' "$BORG_REGISTRY"
    [ "$output" = "widget" ]

    run_zsh_borg window widget-factory
    [ "$output" = "widget" ]

    run_zsh_borg window widget-factory wf
    [ "$status" -ne 0 ]
    [[ "$output" == *"already tmux window"* || "$output" == *"already the tmux window"* ]] || false
    run jq -r '.repositories["widget-factory"].tmux_window' "$BORG_REGISTRY"
    [ "$output" = "widget" ]

    run_zsh_borg window widget-factory "a.b"
    [ "$status" -ne 0 ]
    [[ "$output" == *"'.' or ':'"* ]] || false

    run_zsh_borg window ghost
    [ "$status" -ne 0 ]
}

# The tmux session name is a zsh variable set in the user's config.zsh, NOT exported. The test sets it
# only there, so reaching the Python child proves _borg_py applies it -- an exported var would pass
# whether or not the wrapper forwarded anything.
@test "contract: window reaches the python child with the session name from config.zsh, unexported" {
    printf '%s' '{"repositories":{"widget":{"path":"/tmp/w"}}}' > "$BORG_REGISTRY"
    mkdir -p "$BORG_DIR"
    printf 'BORG_TMUX_SESSION=work\n' > "$BORG_DIR/config.zsh"
    unset BORG_TMUX_SESSION

    run_zsh_borg window widget work
    [ "$status" -ne 0 ]
    [[ "$output" == *"session name"* ]] || false

    run_zsh_borg window widget borg
    [ "$status" -eq 0 ]
}

# python3 -m puts the CURRENT DIRECTORY ahead of PYTHONPATH on sys.path, so a borg_core in the caller's
# cwd (another checkout, or the main clone while a worktree runs) shadows the one borg launched from.
# _borg_py exports PYTHONSAFEPATH=1 (Python 3.11+; the repo runs 3.14) so cwd is never searched.
@test "contract: _borg_py is not shadowed by a borg_core in the caller's cwd" {
    local decoy="${BATS_TEST_TMPDIR}/decoy"
    mkdir -p "$decoy/borg_core/registry"
    : > "$decoy/borg_core/__init__.py"
    : > "$decoy/borg_core/registry/__init__.py"
    echo 'print("DECOY-SHADOWED")' > "$decoy/borg_core/registry/cli.py"

    cd "$decoy"
    run zsh "$BORG" rm no-such-repository
    [[ "$output" != *"DECOY-SHADOWED"* ]] || false
}

# ── borg resume (borg-resume v2, slice S14) ──────────────────────────────────────────────────────
# The zsh arm is a thin delegate to bin/borg-resume; these run it under a real zsh against an isolated ledger.

@test "contract: borg resume status and pause/unpause delegate to borg-resume" {
    command -v jq >/dev/null || skip "jq not installed"
    export BORG_RESUME_DIR="${BATS_TEST_TMPDIR}/resume"
    run_zsh_borg resume status
    [ "$status" -eq 0 ]
    [[ "$output" == *"no records"* ]] || false
    run_zsh_borg resume pause
    [ "$status" -eq 0 ]
    [ -e "$BORG_RESUME_DIR/DISABLED" ]
    run_zsh_borg resume status --json
    [ "$(echo "$output" | jq -r .paused)" = "true" ]
    run_zsh_borg resume unpause
    [ ! -e "$BORG_RESUME_DIR/DISABLED" ]
}

@test "contract: borg resume cancel and run report an unknown rid, and an unknown verb prints usage" {
    command -v jq >/dev/null || skip "jq not installed"
    export BORG_RESUME_DIR="${BATS_TEST_TMPDIR}/resume"
    run_zsh_borg resume cancel r_nope00
    [ "$status" -eq 1 ]
    [[ "$output" == *"no such record"* ]] || false
    run_zsh_borg resume run r_nope00
    [ "$status" -eq 1 ]
    run_zsh_borg resume bogus
    [ "$status" -ne 0 ]
    [[ "$output" == *usage* ]] || false
}

@test "contract: borg help lists resume" {
    run_zsh_borg help
    [[ "$output" == *"resume <verb>"* ]] || false
}
