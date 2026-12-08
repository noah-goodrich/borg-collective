Generated: 2026-12-03

# D1 prior-work catalog: what borg already provides

Read-only catalog of the borg-collective repository at the start of this study, gathered by a scout agent. It is quarantined: the options in `recommendation.md` were generated from the track findings, not from this list. The per-feature table maps features to the components named here. Purposes for `lib/`, `bin/` and `borg_core/` modules are inferred from names where the scout did not read the file.

## Components by capability area

### Orchestration and subagents

- `borg-nanoprobe` (agent): ephemeral worker in its own git worktree, model pinned. `agents/borg-nanoprobe.md`
- `borg-grunt` (agent): cheap mechanical implementation worker. `agents/borg-grunt.md`
- `borg-scout` (agent): read-only recon, Bash guarded. `agents/borg-scout.md`
- `borg-researcher` (agent): from-zero web research, one track. `agents/borg-researcher.md`
- `borg-reviewer` (agent): blind adversarial review, no Bash. `agents/borg-reviewer.md`
- `borg-verifier` (agent): fresh-context PASS/FAIL gate before merge. `agents/borg-verifier.md`
- Dispatch routing rules (doc): subagent_type allowlist, model caps. `docs/agent-routing.md`
- `borg-collective-review` (skill): multi-persona debate of a plan or ship. `skills/borg-collective-review/`
- `borg-review`, `borg-verify` (skills): mid-session diagnostic, verifier spawn. `skills/`
- Lean agent waves (directive): cut fan-out cost. `docs/plans/directives/2026-11-27-lean-agent-waves.md`

### Sessions, windows, containers

- `drone` (CLI): devcontainer lifecycle, tmux layout, Claude launch. `drone.zsh`, `lib/tmux.zsh`, `lib/drone-hooks.zsh`
- `borg` (CLI): orchestrator entry and all subcommands. `borg.zsh`, `lib/borg`
- Queen session (convention): the cross-repository overview session. `skills/borg-link`
- `pane`, `borg-switch` (skills): split a pane, jump between repository windows. `skills/`
- `lib/claude.zsh`, `lib/coco.zsh` (lib): Claude and Cortex launch wrappers.

### Scheduling and background (launchd)

- `borg.usage-watch`: usage sweep, checkpoint at 85%. `bin/borg-usage-watch`
- `borg.pr-watch`: PR state watcher. `bin/borg-pr-watch`
- `borg.cortex-wake`: Cortex wake and watch. `bin/borg-cortex-watch`
- `borg.notifyd`: notification daemon. `bin/borg-notifyd`
- `borg.eval-sweep`: scheduled eval sweep.
- `borg.reap`: stale worktree reaper. `lib/reaper.sh`
- `borg.memory-gate`: `bin/borg-memory-gate`
- `borg.resume-watch`: resumes paused or limit-killed work. `bin/borg-resume`
- `bin/borg-vinculum-watch`: watcher (purpose not read).

### Memory, checkpoints, briefings

- `borg-link-up` / link-down (skill and hooks): flush a session to `.borg/checkpoints/`, restore at start.
- `borg_core/checkpoint`, `borg_core/handoff` (lib): checkpoint read and write.
- `borg-memory-read-log` (hook) and `bin/memory-hits-report`: log reads of memory files.
- `borg-precompact-checkpoint` (hook): checkpoint before compaction.
- `borg-resume` (skill): manual resume after a usage limit.

### Cross-session messaging

- `borg-notify`, `notify` (hooks): Notification and Stop alerts.
- `borg-notifyd` (bin and launchd): notification delivery.
- No cross-machine messaging shipped (see the 2026-09-10 research).

### Usage, cost, spend

- `borg_core/spend`, `borg spend` (lib and CLI): cost ledger, per-session and per-agent spend.
- `borg-usage-watch` (bin and launchd): checkpoint sweep at 85%.
- `borg-dispatch-guard` (hook): hard stop at 92% on Agent and Workflow calls.
- `tool-count-nudge`, `large-output-nudge` (hooks): progress and output-size nudges.
- `borg-statusline` (bin): opt-in statusline glance line.

### Review, verify, merge gates

- `borg-verifier-guard` (hook): Bash guard on the verifier merge path.
- `borg_core/release_gate` (lib): release gate logic.

### Planning and directives

- `borg-plan` (skill): objectives and acceptance criteria.
- `borg-assimilate` (skill): ship checklist, merge, archive the plan.
- `borg-plan-promote` (hook): promotes plan files on Edit or Write.
- `borg_core/planstate` (lib): plan lookup.
- `docs/plans/{directives,severed,assimilated}` (convention): plan lifecycle.

### Hooks (event wiring from `scripts/build-plugin.sh` HOOKS_JSON)

- `borg-link-down.sh`: SessionStart, checkpoint injection.
- `borg-arrival-brief.sh`: SessionStart (startup, resume), arrival brief.
- `borg-resume-hook.sh`: SessionStart, Pre/PostToolUse (Agent, Workflow), Notification, SubagentStart/Stop, StopFailure, SessionEnd.
- `borg-link-up.sh`: Stop, checkpoint flush.
- `notify.sh`: Stop and Notification alerts. `borg-notify.sh`: Notification.
- `bash-guard.sh`, `pre-commit-remind.sh`, `borg-supabase-guard.sh`, `borg-verifier-guard.sh`, `scout-readonly-guard.sh`: PreToolUse (Bash).
- `borg-plan-promote.sh`: PreToolUse (Edit, Write, NotebookEdit).
- `borg-dispatch-guard.sh`: PreToolUse (Agent, Workflow), usage veto.
- `borg-workflow-model-guard.sh`: PreToolUse (Workflow), model pin.
- `borg-agent-model-guard.sh`: PreToolUse (Agent, Task), model pin.
- `borg-nanoprobe-guard.sh`: PreToolUse (Skill, Write, Edit, Bash and others), nanoprobe constraints.
- `borg-precompact-checkpoint.sh`: PreCompact.
- `tool-count-nudge.sh`: PostToolUse (all). `large-output-nudge.sh`: PostToolUse (Bash, Read).
- `borg-memory-read-log.sh`: PostToolUse (Read). `borg-prefer-tool-log.sh`: PostToolUse (Bash).
- `borg-nanoprobe-log.sh`: SubagentStop, run log to `agents.jsonl`.
- Cortex only: `borg-cortex-plan.sh` (plan-mode gate), `borg-cortex-restore.sh` (UserPromptSubmit restore).

### Plugin build and install

- `scripts/build-plugin.sh`: builds the plugin (hooks, agents, skills).
- `borg setup` (CLI): install, including `--statusline`.
- `lib/resume-install.sh`, `lib/borg-hooks.sh`, `lib/launchd-agents.zsh`: install wiring.

### Evals, dashboards, other

- Evals: cortex-agents, session-load, agent-gates, plugin-eval, triggers, link-next, s4-k3, lifecycle-manifests, cortex-skill-trigger, orchestrator-skills; `evals/ledger.json`; `borg_core/evals`.
- Dashboards: `borg link` (board), `borg next` (`borg_core/nextpick`), `borg_core/compass`, `borg_core/census`, `bin/link-parity-harness`.
- Other `borg_core` modules: manifest, recon, registry, reconcile, extensions, gh, link, retention, tidy, statemigrate, watch, timefmt, proc, paths.

## Earlier research, bottom lines

- `2026-07-30-competitive-refresh`: REVISE; no native replacement named; Agent Teams mentioned only as landscape.
- `2026-08-31-plugin-coexistence`: do not pick an ownership model yet; ship a self-healing record. No native replacement.
- `2026-09-03-harness-token-efficiency`: "Repair the meter, then ship the baton"; fix the cost ledger first.
- `2026-09-10-cross-machine-messaging`: durable log on the drone host over a private network. Key finding: nothing outside can wake a running Claude Code session; hooks fire only at turn boundaries.
- `2026-10-30-evals-hillclimbing`: better evals for Claude Code and Cortex; a small test program covers 5 of 22 items.

## Native features borg already declined

- `docs/agents/nanoprobes.md`: "no harness worktree isolation — `isolation: worktree` caused hard failures when the orchestrator CWD is not a git repo".
- `docs/research/2026-05-23-agent-teams/analysis.md`: "adopt the orchestrator-with-isolated-subagents pattern, not agent teams that talk to each other".
- `docs/research/2026-09-10-cross-machine-messaging/recommendation.md`: a running session cannot be woken from outside.
- No explicit rejection found for ScheduleWakeup, CronCreate, /loop, auto-memory or cloud routines. The statusline is used, opt-in.

Prior work catalogued and quarantined; options in `recommendation.md` were generated from zero.
