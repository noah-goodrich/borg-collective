# Implemented, current state and hotkey

Reference moved verbatim from the top-level CLAUDE.md.

## Current State (v2, release v0.9.21)

### Implemented
- Core borg CLI: init, claude, next, link, switch, scan, add, rm, help, and the
  wider command surface below (recon, nanoprobes, spend, doctor, focus, pin/unpin,
  setup, store-secret, down, tidy, reap-worktrees, and more — see `borg help`).
  **`watch` and `sync` were both listed here and NEITHER is a command.** Neither has an arm in
  `borg.zsh`'s case dispatch, and both exit 1 with `unknown command`; removed 2026-08-28. (`sync`
  survived the first removal pass because only `watch` was checked — the whole line has now been run
  name-by-name against the dispatch, which is what a partial sweep costs. The only `cmd_sync` in the
  tree belongs to `merge-tree/coordinator.py`, a different CLI.) `borg help` is the surface of record.
  **The `ls`/`status`/`hail`/`brief`/`briefing`/`refresh` aliases for `link` were removed
  2026-08-10** — six names for one command meant the docs, skills, and research all disagreed
  about what to call it. `borg link` is the only name.
- CoCo (Cortex Code CLI) integration: session discovery, `[X]` badge in `borg link`
- `drone` CLI: up, down, claude, sh, restart, rebuild, fix, feature, cortex, exec, toggle, pane,
  scaffold, link. **`status` was listed here and is not a command** — there is no `cmd_status` in
  `drone.zsh` and no `status)` arm in its case dispatch; `./drone.zsh status` exits 1 with "unknown
  command 'status'". Removed 2026-08-28, same reason as `borg watch` above. The drone table below is
  the surface of record.
- Hooks (18, incl. borg-nanoprobe-guard): borg-link-down.sh (status=active + latest-checkpoint injection), borg-link-up.sh
  (status=idle + uncommitted-changes tracking + no-checkpoint nudge), borg-notify.sh, plus
  bash-guard, borg-dispatch-guard, borg-agent-model-guard, borg-workflow-model-guard, borg-memory-read-log, borg-plan-promote, borg-supabase-guard, borg-verifier-guard, borg-resume-hook, borg-nanoprobe-log, borg-prefer-tool-log,
  notify, pre-commit-remind, tool-count-nudge (full list under Files below)
- Skills (16): adhd-guardrails, borg-link-up, borg-plan, borg-review, borg-assimilate, borg-verify,
  pane, and 9 more (full list under Files below)
- Agents (6, ephemeral nanoprobe roster): borg-grunt, borg-nanoprobe, borg-researcher,
  borg-reviewer, borg-scout, borg-verifier (routing guide: docs/agent-routing.md)
- Usage guardian: 85% checkpoint sweep (bin/borg-usage-watch) + `borg-dispatch-guard.sh`
  >=92% hard-stop veto on new Agent/Workflow dispatch — both fail-open, dispatch-guard is
  default-OFF (`BORG_USAGE_HALT_ENABLED=1` to arm)
- Recon fan-out: `borg recon --json` / the `/borg-link` recon reference — pluggable source adapters, since-mark
  resolution, checkpoint-vs-source contradiction detection. **`recon` retired as a human verb
  2026-08-26** (bare `borg recon` dies pointing at `borg link`); the engine and its two machine
  flags (`--json`, `--adapters`) survive
- Doorways one-screen board (v0.9.10): the Queen page (`borg link --overview`) is one screen of about 50 lines with
  a legend, `--full` restores the long form, and the page no longer contradicts itself; `/borg-link` paints the CLI
  page verbatim; `borg next --line` is a one-line glance (at most 80 columns); `borg setup --statusline` is the
  opt-in Claude Code status line (`--statusline=off` removes it); a tmux `status-right` string is in
  `docs/agents/commands.md`; `/borg-next` shows preview cards (additive `card` field in `--json`). `borg next` no
  longer marks a PR stacked on an open PR as mergeable now
- Arrival brief (v0.9.11): `hooks/borg-arrival-brief.sh` is a SessionStart hook that prints a four-line brief (last
  time, next, watch out, since then) as a visible message when a session starts or resumes in a repository; the Queen
  session gets one line, the same as `borg next --line`; a repository session gets the directory name as its title,
  only when it has none. It is built from the same document as `borg link`, plus one additive `--json` key,
  `focus.since.head_moves`. Directive: `docs/plans/assimilated/2026-10-18-arrival-brief-on-sessionstart.md`
- One owned next list (v0.9.12): `borg next`, `borg link` and the arrival brief read each repository's newest
  checkpoint whole. The items under `Waits on you:` become YOU rows, the `Next Session` items become AGENT rows (a
  checkpoint older than 30 days adds none), and a checkpoint newer than `PROJECT_PLAN.md` replaces the plan row. The
  Queen's own checkpoint feeds the Queen scope, and `/borg-link-up` writes the `Waits on you:` list. A row with no
  owner shows as `unowned` and is counted apart (`+N unowned`), and when a checkpoint holds a Next Session item,
  every surface names it with its owner instead of saying nothing is ready. The repository page shows Last time,
  Waits on you and Next whole, wrapped, capped by whole items with `+N more  borg link --full`; the 5-row cap on
  decisions that are yours shares its slots across repositories so the Queen's rows are not pushed out. `--json`
  gains additive keys only (`hidden.unowned`, `waiting.next`, `waiting.next_items`; `DOCUMENT_VERSION` stays 2).
  `evals/link-next` replaces the `borg-link` and `borg-next` eval waivers. Directive:
  `docs/plans/assimilated/2026-10-20-one-owned-next-list.md`
- 0.9.13: borg-plan in Cortex plan mode. Cortex registers an inject (PostToolUse `EnterPlanMode`), a gate (PreToolUse `ExitPlanMode`, exit 2 without Acceptance Criteria, Scope Boundaries and a Plan-slug; `BORG_PLAN_GATE=off` disables) and a promote (PostToolUse `ExitPlanMode`, writes `docs/plans/PROJECT_PLAN.md` and the team `plan-<task-id>.md`) in `hooks.json`; `tests/cortex_payload_replay.bats` replays synthetic Cortex payloads through every registered hook. Evidence: `docs/evidence/2026-10-cortex-*.md`. Directive: `docs/plans/assimilated/2026-10-22-borg-plan-in-cortex-plan-mode.md`
- 0.9.13: borg's six agents load in Cortex Code. `borg setup` copies `agents/*.md` to `~/.snowflake/cortex/agents/` (`_borg_install_cortex_agents`, `tests/cortex_agents.bats`). borg-grunt and borg-scout carry one-line descriptions (Cortex skipped the folded `>` form) and the Sonnet agents pin `claude-sonnet-5-5` (Cortex ignores the `sonnet` alias and runs the session model); `tests/agent_frontmatter.bats` pins both rules. Cortex registers an agent under its exact `name:`, so the next entry installs the copies as `borg-collective:<name>`.
- 0.9.13: one agent name in both CLIs, and the guard and run logger work in Cortex Code. `borg setup` installs each Cortex agent copy as `name: "borg-collective:<name>"` (`_borg_cortex_agent_copy`), so borg-verify, the routing card and the guard's namespaced allowlist resolve in Cortex too. `hooks/borg-agent-model-guard.sh` is registered in Cortex's `hooks.json` (`Agent|Task`; twelve entries now) with two Cortex-only rules after the shared policy block: a per-call model must be a full `claude-sonnet-*`/`claude-haiku-*` id (Cortex ignores aliases), and Cortex's own Snowflake agents need such a pin. `hooks/borg-nanoprobe-log.sh` and `borg nanoprobes` read `<id>.history.jsonl` beside Cortex's `<id>.json` snapshot, so Cortex rows carry a model and effort and a real write is no longer flagged ZERO-WRITE. Cortex has no per-agent effort, so `borg setup` warns when `CORTEX_THINKING_EFFORT` is `xhigh` or `max`. Tests: `tests/cortex_agents.bats`, `tests/agent_model_guard.bats`, `tests/cortex_hooks.bats`, `tests/cortex_payload_replay.bats`, `tests/zero_write_transcript.bats`, `tests/nanoprobe.bats`, `tests/nanoprobes_columns.bats`; live evidence and its offline replay: `evals/cortex-agents/` (`live.sh` against headless Cortex 1.2.24, `run.sh` in CI). Guide: `docs/agent-routing.md`, "Cortex Code".
- 0.9.13: a smaller session context. The `borg-link-up`, `borg-plan` and `borg-collective-review` skill bodies are shorter, with their reference prose in `references/` files read on demand; a nudge tells the session to start fresh at 75 tool calls; the CLAUDE.md history moved to `docs/agents/learned.md`. PRs 468, 469 and 470.
- 0.9.13: `drone up` starts the shared dev-postgres only for repositories that name it under `.devcontainer/`, so a repository that does not use it no longer starts it. PR 473.
- 0.9.14: skills. `break-glass` is slash-only (`disable-model-invocation: true`, PR 481). `no-unnecessary-read-perms` is retired, `borg-recon` is folded into `/borg-link`, `fable-reviewer` is merged into `/borg-review` ("apply the gates"), and the plugin build prunes removed skill dirs (PR 482). Every skill description is one quoted line (Cortex load check) and `borg setup` reports `cortex skill add` errors (PR 483). Known issue, not fixed: `/borg-review` gates mode does not print its G1 to G5 ledger (issue 510).
- 0.9.14: Cortex. `borg setup` drops borg's dead Cortex skill registrations from `~/.snowflake/cortex/skills.json` on every run (borg-search, borg-recon, fable-reviewer, no-unnecessary-read-perms, simplify, and any borg path whose directory is gone). The SessionStart context lost its duplicate git block and carries a one-line VOCABULARY. PR 513.
- 0.9.14: evals. JSONL run history and `python3 -m borg_core.evals.history --report` (PR 484); the weekly live eval sweep and its launchd agent `borg.eval-sweep`, opt-in with `BORG_EVAL_SWEEP=1 ./install.sh`, paid, personal machine only, `borg doctor` row OK when not installed (PRs 492, 493); `tiers` in the eval ledger (PR 494); `evals/agent-gates` (PR 497); `evals/orchestrator-skills` (PR 499).
- 0.9.14: agents and hooks. `borg-researcher` runs on Haiku (PR 505). A PostToolUse hook nudges after a tool result over 8000 characters, and the borg-managed rules gain "Narrow reads" (PR 507). `borg-scout` gets read-only Bash behind an `agent_type` guard, the Cortex copy keeps no Bash, and the managed rules say Grep/Glob "where the session has them, otherwise grep/find through Bash" (PR 508). Nanoprobe skill grants: a brief declares `- Skill: <name>`, the Agent guard denies an ungranted one at spawn, grants are `- Grant-skill:` lines in the machine-layer brief, and nanoprobes return `SKILL-NOT-GRANTED` or `SKILL-RAN` (PR 511). The check-in nudge uses context size after `borg setup --statusline` (75-call count otherwise), and a PreCompact hook writes an automatic checkpoint that carries the previous checkpoint's rows forward (PR 509, issue 503).
- 0.9.14: CLI. `borg handoff write|check`, one PR thread per worker handoff (PR 506). `borg setup` asks `git check-ignore` before appending `.borg/state.json` to a repository's `.gitignore` (PR 495). `scripts/build-plugin.sh --help` prints usage, unknown flags exit 2 (PR 514).
- 0.9.15: gates. A Stop hook (`hooks/borg-decision-gate.sh`, `BORG_DECISION_GATE=0` disables) blocks once per turn a plain-list decision request and sends the agent to AskUserQuestion; link-up stores decision cards and the managed rules gain a Decisions section (PRs 553, 572). `hooks/borg-chores-gate.sh` denies a nanoprobe's first push once unless `borg chores run` ran (`BORG_CHORES_GATE`), and the commit reminder reaches every form of `git commit` and `git push` (PR 597). `/borg-verify` has one verifier run and no fix loop, and `borg pr gate --wait` holds an empty check list pending (PR 594).
- 0.9.15: board and state. Status, last touched and dirty are derived at read time and no longer written (PRs 583, 588). `borg link` draws open stacks and has `--stacks` (PR 535). `PROJECT_PLAN.md` is never tracked, a link to the in-flight directive (PR 551).
- 0.9.15: spend, usage and resume. `borg spend --session <id>` (PRs 563, 574, 582). `/usage` parsed by shape with a status-line rate-limit source (PR 543). `borg-resume` never relaunches a live pid (PR 540). `borg canary` gates Claude Code CLI upgrades (PRs 592, 593). `borg setup` sets output caps (PR 526). The Queen startup context is trimmed (PR 603).
- 0.9.15: Cortex hook parity (PRs 518, 519), the checkpoint restore through UserPromptSubmit (PR 522), and a skill-trigger probe (PR 542). Evals: sweep covers agent-gates and orchestrator-skills with a $15 then $25 cap (PR 523), trigger suites (PRs 548, 556, 557, 558). CI: parallel bats (PR 527), a VERSION-bump gate for plugin-content changes (PR 550).
- 0.9.15 was tagged without a plugin mirror; 0.9.16 is the first mirrored release since 0.9.14.
- 0.9.16: SessionStart skips finished directives and summarises past frontmatter (PR 607).
- 0.9.17: guards and fixes. The plugin build no longer prepends the borg-on-PATH early exit to the eight safety guard hooks (PR 611). `/borg-verify`: the orchestrator creates and removes the verify worktree (PR 617). `borg doctor` reports a seat with no `rate_limits` as UNSUPPORTED (PR 616). `break-glass` declines global-class rules even when told confirmed (PR 615). `borg spend` freezes the PR-counter wrapper list (PR 614). `borg next` treats a parked PR as the human's (PR 613). The reaper judges detached worktrees by their own commit (PR 610). Usage parsing matches the limits-breakdown heading on its stable part (PR 608). Tests: PRs 612, 619.
- 0.9.18: drone hardening and the chores reviewer. `borg link --stacks --merged` shows merged stacks and `--all` means archived repositories only (PR 633). Drone stages `~/.claude.json` instead of mounting the home dir (PR 634), mounts host config read-only and has doctor flag rw mounts (PR 635), makes SSH agent forwarding opt-in with `drone up <repository> --ssh` (PR 637), and `drone exec` reaches nanoprobe worktrees (PR 638). `borg-linkup-all` ships in the repo (PR 618). `borg chores run` starts a read-only Sonnet reviewer (PR 643) under a total gate deadline (PR 642), with the #597 follow-ups closed (PR 628). Resume classifies a claude pane by its process tree (PR 631). The nanoprobe refuses optional-step briefs (PR 621). The plugin build fails on version-vs-content drift (PR 632). Smaller fixes: PRs 620, 622, 623, 624, 625, 627, 630. Evals: PRs 626, 629. Docs: PR 644.
- 0.9.19: past-session recall and the cold-return guard. A transcript archive hard-links every `~/.claude/projects` transcript into the state root from SessionStart, PreCompact and SessionEnd hooks (PR 651), `borg recall archive --check` and a `borg link --brief` warning flag a stale or incomplete archive (PR 652), and `borg recall purge` removes archive names (PR 653). The cold-return guard holds the first prompt of a cold, large session (PR 658, below). The price table uses the 5.x list prices, which fixes `borg spend` and the guard's cost line (PR 660). Docs: the recall research and directive (PR 650) and the session-spend directive (PR 656).
- 0.9.20: the card gate and recall groundwork. The decision gate checks that one-line `Waits on you` decisions in written checkpoints are cards, in dry mode by default with a `card-gate.jsonl` ledger (PR 672, `BORG_CARD_GATE`), and `borg checkpoint-prepare` prints `CARRY_FORWARD` so link-up rewrites carried one-liners as cards (PR 673). Recall gets its catalog schema and sync (R2a, PR 666) and a deny hook for manual transcript reads (R2c, PR 665). Recall search commands (`borg recall`, show, rebuild, stats, bench) land in PR 669, and the recall deny hook stops false positives on plain code searches and no longer starts python per tool call (PR 679). Docs: one setup page (PR 663), R2 spec decisions (PR 664), six directives assimilated (PR 671), the accepted card gate (PR 676).
- 0.9.21: the cold-return guard writes a fresh checkpoint before it holds a prompt, so `/clear` restores this session's work instead of an older checkpoint (PR 682, trigger `cold-return` through the PreCompact writer).
- `borg-sync` (lib/borg-sync.zsh): mtime-based file sync helpers shared by the CLI and hooks
- Auto-memory read instrumentation: `borg-memory-read-log.sh` (PostToolUse/Read) logs every read
  of a Claude Code project-memory file to `$BORG_DIR/memory-hits.log`; `bin/memory-hits-report`
  computes reads/session against a pre-registered null (see cairn's decommission research)
- Work/life boundary checks on switch
- Capacity warnings
- tmux hotkey (Ctrl+Space >)
- Registry-based repository tracking with atomic writes
- User-authored session checkpoints at <repository>/.borg/checkpoints/<ts>.md (via /borg-link-up)
- Session context loaded at start from the latest checkpoint
- `borg init` launches the Queen: morning briefing from registry + checkpoints

### Hotkey

`Ctrl+Space >` — jump to most pressing repository (runs `borg next --switch`)


### Cold-return guard (0.9.19)

**Cold-return guard (`borg-cold-return-guard.sh`, UserPromptSubmit, 2026-12-11)**: a thin wrapper over `borg_core/spend/cold_guard_hook.py` (decision in `cold_guard.py`, prices in `spend/pricing.py`). Exit 2 holds the first prompt of a main session whose last API call is over 60 minutes old (the 1-hour cache) with over 120K tokens of context; the hold message is the stderr. Before printing it, a hold writes a fresh checkpoint through the PreCompact writer (`precompact_hook.write_checkpoint`, trigger `cold-return`, into the repository root's store) and the message says `/clear` restores the checkpoint just written; a writer exception or empty return falls back to the newest checkpoint's age and still holds (0.9.21, PR 682). Never held: a payload with `agent_id`, a prompt starting `/` or `!` (`/clear` must always get through), `BORG_COLD_GUARD=0` or `BORG_NO_SESSION_HOOKS=1`. Any prompt in the same session within 10 minutes of a hold passes (state `cold-guard/<session_id>.json` in the state root, written BEFORE the hold so an unwritable directory fails open instead of looping). Every hold and pass appends a row to `cold-guard.jsonl` (rotated; `BORG_LOG_CAP_BYTES` honored). It reads only the last 256 KB of the transcript (about 0.08 s on a 20 MB one). The wrapper turns every status but the deliberate 2 into 0. Cortex: stays out on purpose (UserPromptSubmit unverified there). Ships in 0.9.19 through the plugin build. Tests: `tests/cold_return_guard.bats`, `borg_core/spend/test_cold_guard.py`.

### Card gate (0.9.20)

**Card check in the decision gate (`hooks/borg-decision-gate.sh`, #672)**: judges the checkpoints a turn wrote and flags `Waits on you` one-liners that read as decisions (`card_gaps`, `card_reason` in `borg_core/decisiongate/core.py`). `BORG_CARD_GATE` is `dry` (default; appends to `card-gate.jsonl`, never blocks), `block` (once per turn, shared marker with the final-message check) or `0`. **CARRY_FORWARD (#673)**: `borg checkpoint-prepare` prints the previous checkpoint's one-line decisions and `borg-link-up` rewrites each as a card (`borg_core/checkpoint/prepare.py`, `prepare_shell.py`). Directive: `docs/plans/directives/2026-12-07-link-up-enforces-decision-cards.md` (accepted 2026-12-13). Follow-ups: #674 (dedupe dry rows before the dry week is read), #675. Tests: `tests/decision_gate.bats`, `borg_core/decisiongate/test_core.py`.

### Past-session recall: deny hook and usage logs (R2c, unreleased until R2b merges with it)

**Recall deny hook (`hooks/borg-recall-deny.sh`, PreToolUse `Bash|Grep|Glob|Read`, plugin `HOOKS_JSON` and `_BORG_CORTEX_HOOKS`)**: a thin wrapper over `borg_core/recall/deny.py`. A main session's call naming `~/.claude/projects/**.jsonl` (or `CLAUDE_CONFIG_DIR`'s) or the archive dir `<state>/transcripts/` exits 2 with `borg recall "<terms>"` and `borg recall show <pointer>` in the reason. A payload with any `agent_type`, a command whose first word is `borg` or `drone` (also `git`, `gh`, `echo`, `printf`), and per-project `memory/` files pass. A Bash call is denied only when ONE pipeline segment runs a reader (grep, rg, find, cat, jq, ...) AND has a transcript path as an argument; a grep pattern such as `".claude/projects"`, or `ls <dir> | head` (the path in another segment), passes (#668). Python-style interpreters keep the looser rule (the segment mentions a transcript location). The pure-bash early exit tests only the payload with `transcript_path` (and `cwd`, except for Grep and Glob) cut out, so an ordinary main-session payload no longer starts python. `BORG_RECALL_DENY=0` is read only from the hook's own process environment (set at session launch); the call is then allowed and logged as `deny` with `override: true`, and a prefix in the command text never counts. The deny reason names commands that exist only once R2b merges, so this ships in the same release as R2b. Tests: `tests/recall_deny.bats`, `borg_core/recall/test_deny.py`.

**Usage logs (`borg_core/recall/usage.py`)**: `<state>/recall/usage.jsonl` (events `query`, `show`, `deny`, `refused`, `rewrite`, `rebuild`; each carries `ts`, `session_id`, `agent`, `origin`) and `<state>/recall-eval/misses.jsonl` (the retro queue: a row per deny, override, zero-hit query and reworded re-query, with `ts`, `kind`, `session_id`, `transcript_path`, `cwd`, `terms` or `target`, `origin`, `signature`). `origin` is `organic` unless `BORG_RECALL_ORIGIN` names eval, subagent or cron, an `agent_type` is present (subagent), or `CLAUDE_CODE_ENTRYPOINT=sdk-cli` (eval). R2b calls `log_event`, `log_zero_hit`, `log_reworded` and `stats_text`; `python3 -m borg_core.recall.usage stats [--weeks N]` prints the metrics today. `borg recall purge --all --yes` removes both logs. Tests: `borg_core/recall/test_usage.py`.

**Retro trigger (`borg_core/recall/retro.py`, `hooks/borg-recall-retro.sh`, R2d AC12)**: a Stop hook (Claude only; registered in `HOOKS_JSON`, Claude-only in `borg.zsh`) blocks the stop once when this session's own organic misses in `misses.jsonl` have no row in `<state>/recall-eval/retros.jsonl`, and the reason has the session spawn one background `borg-collective:borg-nanoprobe` per miss (no model or effort override) with a brief that reproduces the miss, classifies the root cause, opens a fix PR and runs `borg recall retro done <signature> --pr <url> --q ... --expect <pointer>`, which appends the private `golden.jsonl` row and marks the miss done. At most 2 retros per session, deduped by `signature` across sessions; the ledger row is written before the block, and a ledger that cannot be written means no block. Misses with no retro (Cortex, a closed session, past the cap) show as one `▸ SIGNALS` line on the Queen's `borg link` (`recall_retros` in `--json`) and list with `borg recall retro pending`. `BORG_RECALL_RETRO=0` disables the hook. Tests: `borg_core/recall/test_retro.py`, `tests/recall_retro.bats`, `borg_core/link/test_render.py`. Pending until a release is installed: the one live retro PR the criterion asks for.
