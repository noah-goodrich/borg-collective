# File map

Reference moved verbatim from the top-level CLAUDE.md.

### Files

```
borg.zsh                    Main CLI (case dispatch over cmd_* functions)
drone.zsh                   Repository lifecycle (forked from dev.sh + drone claude)
lib/
    registry.zsh            Registry CRUD for ~/.config/borg/registry.json
    tmux.zsh                tmux window listing + switching
    claude.zsh              Session discovery from ~/.claude/projects/
    coco.zsh                Session discovery from ~/.snowflake/cortex/conversations/ (one JSON per session with its working directory, plus a history file)
    desktop.zsh             Claude Desktop session reader
    colors.zsh              tmux window color helpers (registry → hash fallback)
    secrets.zsh             `borg store-secret` idempotent secrets.zsh patcher
    drone-hooks.zsh         Host-side pre-up/post-down borg-hooks runner for drone
    drone-ssh.zsh           SSH agent forwarding opt-in for drone up (registry ssh_agent, docker-compose.ssh.yml)
    drone-stage.zsh         ~/.claude.json staging mount for drone up; drone doctor scan
    reaper.sh               Shared staleness predicate (portable sh, hooks + zsh CLI)
    recon/adapters/         Recon adapter scripts (e.g. recon-adapter-github)
    borg-hooks.sh           Shared bash helpers for hook scripts (sync, session-mode classifier)
    borg-sync.zsh           mtime-based file sync helpers for the zsh CLI (mirrors borg-hooks.sh)
borg_core/                  Python core the CLI dispatches into (see Architecture Rules)
    paths.py                Config-path resolution + defaults (the CLI's `_borg_py` mirror)
    evals/history.py        Eval run history: store I/O + CLI
    evals/runstats.py       Pure half: parse result, record, Wilson, report
    evals/sweep/            Weekly live eval sweep: core.py (pure), shell.py, cli.py
    nextpick/sweeprow.py    Pure: the `borg next` item the eval sweep raises
    nextpick/canaryrow.py   Pure: the `borg next` rows the canary fix worker raises (state: <state root>/canary/fix-<version>.json)
    launchd/borg.eval-sweep.plist   Weekly sweep agent (opt-in: BORG_EVAL_SWEEP=1)
    handoff/                `borg handoff`: core.py (pure template + lint), shell.py, cli.py, fixtures/
    chores/                 `borg chores run`: core.py (pure command parser), scan.py (stale mentions), cli.py, gate.py (one-time stop decision)
    recall/archive.py       `borg recall archive`: hard-link transcript sweep into <state root>/transcripts/ (layout and stamp in its docstring); test_archive.py
    recall/canary.py        `borg recall archive --check`: coverage canary (unarchived transcripts, stale or missing stamp), one line in `borg link --brief`; test_canary.py, tests/briefing.bats
    recall/purge.py         `borg recall purge`: remove archive names (session, project or all), tombstones in .purged.json that `archive.sweep` and the canary honor; test_purge.py
    recall/catalog.py       recall catalog (R2a): `<cache root>/recall.db` schema, connect, meta, stale check; test_catalog.py
    recall/extract.py       transcript line -> rows whitelist, EXTRACTOR_VERSION; test_catalog.py
    recall/sync.py          catalog sync (append with tail fingerprint, rewrite, dir-mtime discovery, term_df) and `rebuild()`; the hook runs its CLI; test_sync.py
    recall/query.py         recall query (R2b): terms, df refusal, query deadline and window retry, render, `show`; test_query.py
    recall/health.py        briefing lines (R2d): catalog freshness check, day-7 data review reminder, `borg recall reviewed` marker; test_health.py, tests/briefing.bats
    recall/cli.py           `borg recall <terms>|show|rebuild|stats|reviewed|bench`: sync, query and usage logging; test_cli.py
    registry/               Registry read/write core, shell adapter, CLI entry
    recon/                  Recon fan-out engine: since-mark, adapters, merge (was lib/recon.sh)
    extensions/             Local-extension resolution: layer precedence, prefer-tool, liveness
    manifest/               Reader for <repository>/.stacks/ manifests, one root
    link/                   `borg link` document build + renderer
        core.py             Registry/plan/checkpoint reads, scope resolution, relative time
        grid.py             Manifests → the topology wire: levels, nodes, parents/children/seq
        shell.py            The impure rungs: adapter sweep, targeted `gh` fetch, manifest load
        picture.py          PURE topological picture — refs+edges in, ANSI rows out. No I/O.
        render.py           `document()` + the seven-section SECTIONS spine; calls picture.py
        cli.py              argparse, `_mode` (json|porcelain|human), BrokenPipeError, dispatch
hooks/
    borg-link-down.sh       SessionStart → status=active + latest-checkpoint injection
    borg-arrival-brief.sh   SessionStart (startup|resume) → the arrival brief as a systemMessage
    borg-link-up.sh         Stop → status=idle + uncommitted warning + checkpoint nudge
    borg-notify.sh          permission/elicitation Notification → status=waiting + waiting_reason
    borg-plan-promote.sh    PreToolUse (Edit/Write/NotebookEdit) → auto-promote ExitPlanMode plan
                            Cortex: PostToolUse ExitPlanMode → plan from tool_input.plan (+ team plan file)
    borg-cortex-plan.sh     Cortex only: PostToolUse EnterPlanMode inject, PreToolUse ExitPlanMode gate
    bash-guard.sh           PreToolUse (Bash) → destructive-pattern hard-block + RO pre-approval
    borg-memory-read-log.sh PostToolUse (Read) → logs project-memory reads to memory-hits.log
    borg-dispatch-guard.sh  PreToolUse (Agent/Workflow) → >=92% usage hard-stop veto (default-OFF)
    borg-agent-model-guard.sh     PreToolUse (Agent|Task) → deny-by-default subagent_type allowlist + sonnet/haiku, low-high caps
                                  Cortex: full model ids; its Snowflake agents need a pin
    borg-workflow-model-guard.sh  PreToolUse (Workflow) → every agent() must pass the same allowlist/caps (fail-closed)
    borg-prefer-tool-log.sh PostToolUse (Bash) → logs bypasses of a live prefer-tool preference
    borg-supabase-guard.sh  PreToolUse (Bash) → blocks non-stillpoint supabase start/stop/db reset
    borg-verifier-guard.sh  PreToolUse (Bash) → verifier: git/gh reads
    borg-nanoprobe-guard.sh PreToolUse (Skill/Write/Edit/Bash) → nanoprobe: skill grant + no borg/extensions access
    borg-resume-hook.sh     Events → borg-resume ledger (append-only)
    notify.sh               Host-side macOS notification on turn completion (skipped in-container)
    pre-commit-remind.sh    PreToolUse (Bash) → commit/push reminder, any form; nanoprobe: tidy + `borg chores run`, main: /simplify
    borg-chores-gate.sh     PreToolUse (Bash) → nanoprobe: first push or pr create denied once unless `borg chores run` ran
    borg-transcript-archive.sh  SessionStart, PreCompact, SessionEnd → detached `borg recall archive --quiet`, then `python3 -m borg_core.recall.sync --quiet` (tests/transcript_archive_hook.bats)
    tool-count-nudge.sh     PostToolUse → review reminder every 75 tool calls
skills/ (16)
    adhd-guardrails/        Cognitive load guardrails (always active)
    borg-plan/              Project planning + Collective review
    borg-assimilate/        Shipping checklist + Collective review + execution
    borg-collective-review/ Adversarial multi-persona review (The Collective)
    borg-review/            Mid-session diagnostic + loop detection + start-of-change gates (references/gates.md)
    borg-link/              The front door: Queen overview, this directory's page, recon (references/recon.md)
    borg-link-up/           Flush session state to <repository>/.borg/checkpoints/<ts>.md
    borg-verify/            Independent pre-merge evaluator gate (spawn reviewer, PASS/FAIL verdict)
    borg-next/              "What should I work on?" priority answer
    borg-resume/            Auto-resume a workflow paused/killed by a session or usage limit
    borg-switch/            Switch to a repository's tmux window by name
    break-glass/            Add a local permission exception to a repository's settings.local.json
    pane/                   Split the current tmux pane in a given direction
agents/ (6, ephemeral nanoprobe roster; routing guide is docs/agent-routing.md)
    borg-nanoprobe.md       Default worker: one discrete unit of work, manages its own worktree
    borg-grunt.md           Narrow mechanical task executor
    borg-researcher.md      Read-heavy investigation/research subagent
    borg-reviewer.md        Blind proposal review (diffs: /code-review)
    borg-scout.md           Lightweight recon/discovery subagent
    borg-verifier.md        Read-only pre-merge evaluator (PASS/FAIL)
bin/borg-statusline         Statusline script `borg setup --statusline` installs (opt-in): `borg next --line` + model/context
bin/borg-linkup-all         Orchestrator helper (installed to `~/.claude/bin` by `borg setup`): tells every drone's claude pane to run /borg-link-up, write the checkpoint and stop. Test: `tests/linkup_all.bats`
state root next-glance      `<state root>/next-glance`: `<epoch>\t<glance line>`, ONE cache file. Written (atomic) by
                            `borg link` only (`link.cli._record_glance` -> `render.glance_line`, via `nextpick.shell.write_glance`),
                            read by `borg next --line` in zsh. Not a `.borg/` store, so the reader census does not list it.
install.sh                  Installer: deps, symlinks, hooks, skills, launchd agents, tmux keybinding
lib/launchd-label.zsh       THE launchd label resolver (see "launchd labels" under Key Patterns)
lib/launchd-agents.zsh      borg setup warning for shipped launchd agents that are not loaded
lib/gitignore.zsh           borg setup: append .borg/state.json to .gitignore only when git does not already ignore it
lib/output-caps.zsh         borg setup: add-only BASH_MAX_OUTPUT_LENGTH and CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS to ~/.claude/settings.json .env
launchd/                    Templates; Label is `{{LABEL}}`, installed as <label>.plist
    borg.notifyd.plist      LaunchAgent: borg-notifyd (fswatch daemon)
    borg.cortex-wake.plist  LaunchAgent: borg-cortex-watch (30s interval)
    borg.reap.plist         LaunchAgent: borg reap-worktrees (hourly)
    borg.usage-watch.plist  LaunchAgent: borg-usage-watch (usage guardian sweep)
    borg.pr-watch.plist     LaunchAgent: borg-pr-watch (default-OFF; can post to GitHub)
    borg.memory-gate.plist  LaunchAgent: borg-memory-gate (daily read-instrument check)
docs/
    boris-workflow.md       ELI5 guide to the workflow (start here)
    extensions.md           Local extensions: layers, load points, the prefer-tool type
    plans/assimilated/      Shipped plans for borg-collective itself (per-repository convention)
    plans/directives/       Backlog for borg-collective itself; every repository owns its own
    ...
```

### Machine-local stores

- `~/.local/state/borg/evals/history.jsonl` (`${XDG_STATE_HOME:-$HOME/.local/state}/borg/evals/history.jsonl`): the eval run history, one JSON line per live eval case (ts, harness, case, git_sha, model, cost_usd, turns, input/output tokens, verdict, reason). Never committed. `BORG_EVAL_HISTORY` overrides the path, and every test sets it. Writer: `python3 -m borg_core.evals.history --record`, called by the live harnesses under `evals/` (lifecycle-manifests, session-load, cortex-agents, link-next); `--skip-model` runs record nothing. Reader: `python3 -m borg_core.evals.history --report` (a Wilson 95% interval per case, then the per-SHA trend; skip and error are counted, not rated). The pure half (parsing, Wilson, summary, report lines) is `borg_core/evals/runstats.py`, listed under Domain; `history.py` does the file, environment and git I/O and is unclassified on purpose (like `shell.py`).
- `~/.local/state/borg/evals/sweep-last.json` (`<state root>/evals/sweep-last.json`): the last weekly eval sweep's summary, replaced whole after every sweep by `python3 -m borg_core.evals.sweep.cli` (`borg_core/evals/sweep/`; the run is the launchd agent's job, step 1c-B). One JSON object, keys pinned by `test_summary_keys_are_pinned...` in `borg_core/evals/sweep/test_core.py`. Readers must ignore unknown keys and treat an unknown `schema` as unreadable. Keys: `schema` (int, 1), `ts` (ISO UTC, sweep finished), `started` (ISO UTC), `git_sha` (checkout HEAD or null), `model` (the pinned id, default `claude-opus-5-5`, override `BORG_EVAL_SWEEP_MODEL`), `cap_usd` (10), `case_cap_usd` (1.5), `spend_usd` (recorded spend, a null cost counting as the ceiling), `halted` (`""`, or the reason the usage guardian skipped the whole sweep), `cases` (list of `{harness, case, verdict, reason, cost_usd}` with verdict `pass|fail|skip|error`, reason `""` for pass and fail, cost a number or null), `counts` (`{pass, fail, skip, error}`), `needs_attention` (true when any case is skip, error or fail, or `halted` is set). Budget rule: an invocation starts only if spend so far plus the ceiling of every case in it is at most the cap; otherwise its cases are recorded as `skip` in the history and the summary.
- `scripts/build-plugin.sh` Phase 7 (drift check, #521): generated content that differs from the committed mirror at an unchanged `VERSION` exits 1 instead of warning; `borg setup` still continues (its pipe to `sed` masks the exit) but prints the error. Test: `tests/build_plugin_drift.bats`.
- `borg_core/release_gate/` (`core.py` pure verdict, `shell.py` git facts, `cli.py`; entry point `scripts/release-gate.sh`; tests: `borg_core/release_gate/test_*.py` and `tests/release_gate.bats`; job: `release-gate` in `.github/workflows/release-gate.yml`, its own workflow so a label change re-runs only the gate, and only for PRs into `main`): the plugin release gate (#536). A PR that changes plugin content passes only with the `unreleased` label, or when head `VERSION` is strictly greater than base `VERSION` in semver order (build metadata ignored) and `v<head VERSION>` is not tagged. Plugin content is every hook and lib file `scripts/build-plugin.sh` names, `build-plugin.sh` itself, `agents/*.md` (top level), and files under `skills/<name>/` where `SKILL.md` exists (not dotfiles, not a top-level `skills/README.md`). The checks run in order: no plugin content changed means OK and `VERSION` is never read; then the label; then `VERSION` is read and validated. The label alone passes the gate; listing the PR under "Main after X (unreleased)" in `docs/upgrading.md` is a release-note convention the failure message recommends, not a check. The gate fails closed on a missing or empty `VERSION`, a derivation failure, a diff or tag-list error, and a clone with no `v*` tags (fetch tags). `scripts/release-gate.sh paths` prints the derived list. The workflow runs the gate code of the event base; when that base has none (a PR opened before the gate landed keeps its old base), it runs the current `origin/main` copy, falls back to the PR's own copy only when main has none either (the PR that adds the gate), and with no gate anywhere fails with a message instead of exit 127 (#578).
- `scripts/lint-bats.sh` (`make lint-bats`, run by `make lint` and CI's lint job; tests: `tests/lint_bats.bats`): flags a single-line bare `[[ ]]` that is not the last command of its `@test`, which cannot fail the test under macOS bash 3.2 (#576). No allowlist. `make test-bats` also runs bats under a bash 5 when one is installed (`BATS_BASH_CANDIDATES`), with a one-line notice when none is.
