Generated: 2026-12-03

# Claude-native features vs bespoke borg tooling

Decision-design research. Scope record: [brief.md](brief.md). Track findings: [tracks/](tracks/).

Design review: blind review run 2026-12-03, verdict revise; after revision, one re-review, verdict uphold. See [Blind review](#blind-review).

AI-scoring: 93/100 (article mode, all eight categories; 85 before one revision pass)

## Glossary

- **borg**: this repository's orchestration layer: two shell CLIs (`borg`, `drone`) plus plugin skills, agents and hooks.
- **drone**: a long-lived devcontainer for one repository, opened in its own tmux window.
- **Queen**: the one cross-repository Claude session that briefs and watches the others.
- **nanoprobe**: a short-lived borg subagent that does one task in its own git worktree.
- **hook**: a script Claude Code runs on an event, such as before a tool call (PreToolUse).
- **skill**: a `SKILL.md` instruction package invoked as `/name` or picked by the model.
- **subagent**: a helper Claude session spawned with the Agent tool, with its own context.
- **worktree**: a second checkout of the same git repository in another folder, on another branch.
- **launchd**: macOS's job scheduler. borg's background watchers run under it.
- **Cortex Code (CoCo)**: Snowflake's agent CLI. borg's skills, agents and hooks must also run there.
- **seam**: one borg capability (scheduling, messaging, review) with a clear inside and outside.
- **canary**: a cheap check that fails loudly when something borg depends on changes.

## The short version

Think of Claude Code as a building we rent and borg as everything Noah built inside it: shelves, wiring, a doorbell that rings on the phone. Over the past eleven months the landlord has renovated roughly once a day (about 330 releases in the 2.1 line between 2026-01-07 and 2026-11-24), and a lot of those renovations are built-ins that look like borg's shelves. The question was simple to ask and tedious to answer: for every built-in the landlord now offers, do we rip ours out, mount ours on theirs, or keep our own?

We counted every built-in. There are 104: 64 inside the Claude Code CLI and 40 on the wider platform. That includes Claude Ship, announced 2026-11-23 for Team and Enterprise orgs, which bundles three hosted GitHub PR agents: Code Review (GA before the bundle existed) plus the new PR Steward and Claude Approvals. Forty-eight of the 104 have nothing to do with borg. Of the 56 that overlap, the answer is mostly "mount ours on theirs" (34 rows), and 27 of those describe code borg already has. Twenty-two say keep our own, and none say rip ours out: the draft had three, and the blind review knocked down all three with borg's own code and earlier research (see [Blind review](#blind-review)).

The keeps cluster around five things the built-ins cannot do yet, and three of them come down to where the work runs. borg's watchers are shell jobs that read local state with no session open, while every native scheduler runs a model prompt, in a session or in the cloud. A devcontainer session sits behind a wall that native messaging cannot cross from the host, and native worktree isolation stops at the one repository Claude started in. The other two are about what borg can see and who else reads it: no script can get at the `/usage` breakdown, and Cortex reads only part of what Claude Code reads.

The most useful finding is about timing rather than any one feature. The landlord renovates about once a day, and across all 448 changelog versions there are 64 Removed, Deprecated or Unshipped lines, 32 of which T4 classed as things a plugin or settings file could depend on (a lower bound, since "Changed" lines escape the count). Auto-update is set off on this machine, so moving to a new CLI is a step borg can own, and today a small local job takes that step as soon as a new version lands. Put a canary in front of that job and churn becomes a failed check on a quiet afternoon instead of a broken morning.

## Recommendation

**Adopt Option E, native seams with a canary**, as borg's standing rule for native features: use the native mechanism under borg's policy by default, keep bespoke code only where a documented hard limit or Cortex requires it, and pin every native feature borg depends on with a canary that gates each CLI upgrade.

The rule, applied per feature:

1. **Replace** when a native feature does the whole job of a borg component or plan, works on this plan tier, and the job has no Cortex side.
2. **Extend** when the native feature supplies the mechanism and borg supplies the policy (guards, model pins, stop conditions, naming).
3. **Keep** when the job hits one of the five hard limits above, or when the native feature is still a research preview (revisit at GA).
4. **Not applicable** when no borg component touches the job.

Applied to all 104 features, the rule sorts them like this:

| Decision | Rows |
|---|---|
| Replace | 0 |
| Extend | 34 |
| Keep | 22 |
| Not applicable | 48 |
| Total | 104 |

What to do, in order; each item names the rows that back it. Do now:

- **Gate CLI upgrades on a canary.** Auto-update is set off on this machine (`DISABLE_AUTOUPDATER=1`, `autoUpdates: false`), but a launchd job in the dotfiles points the launcher at the newest installed version as soon as one lands, and its own comment warns the updater can switch auto-update back on. The gate goes at that step: the job advances the launcher only after the canary passes against the new version, or the new version installs to a staging path and the canary runs there first. The canary runs three checks: grep its new changelog sections for Removed, Deprecated, Renamed, Unshipped and Changed lines that name anything on the [Canary list](#canary-list); run borg's offline test suite; and run three live probes (a SessionStart hook fires under `-p`, a nanoprobe's handback reaches `agents.jsonl`, the statusline JSON still carries `rate_limits`). The grep is only a lower bound, since T4 found a reserved skill name that never reached the changelog, which is why the live probes exist. (T1-22, T1-38, T1-56, T4)
- **Time the guards.** Measure each PreToolUse guard against its 5 or 10 second timeout. Keep them fail-open as the dispatch guard's written contract says, and keep them fast enough that the timeout never decides anything. (T1-18)
- **Feed `/skill-doctor` into AC4** of the usage-panel directive for the skill listing, and keep `tests/context_budget.bats` as the cap. (T1-11)
- **Send diff review to `/code-review` in Claude Code.** borg-reviewer keeps proposals and the Cortex side; borg-verifier stays the merge gate. (T1-51)

Status 2026-12-07: all four do-now items shipped on main on 2026-12-03: the canary in [#592](https://github.com/noah-goodrich/borg-collective/pull/592) (with the statusline-probe fix in [#593](https://github.com/noah-goodrich/borg-collective/pull/593)), the guard timing and fail-open pin in [#591](https://github.com/noah-goodrich/borg-collective/pull/591), `/skill-doctor` for AC4 in [#589](https://github.com/noah-goodrich/borg-collective/pull/589), and the `/code-review` routing in [#590](https://github.com/noah-goodrich/borg-collective/pull/590).

Trial next, one at a time, each behind the path it would replace:

1. The inbox socket as vinculum's delivery leg inside a container, instead of `tmux send-keys`. (T1-25)
2. Remote Control from inside a drone. If a second machine can reach it, re-open the cross-machine plan. (T2-12)
3. A WorktreeCreate hook so `claude -w` sessions land in borg's worktree layout. (T1-37)
4. `claude-code-action` on a schedule for the live eval tier, capped with `--max-budget-usd`. (T2-07)
5. Cortex reading `.claude/` content natively, which could shrink the Cortex step in `borg setup`. Snowflake's extensibility page says Cortex reads `.claude/skills`, `.claude/agents` and hooks from `.claude/settings*.json`, blocking only on PreToolUse and PermissionRequest. (T3)
6. `/batch` for single-repo mechanical splits. (T1-27)
7. A mod that shows the board in a band, and `/goal` seeded from locked acceptance criteria with a turn cap. (T1-14, T1-47)

Keep building: the launchd watchers, vinculum and the cross-machine plan, nanoprobe-managed worktrees, the spend ledger, checkpoints, the verifier gate, borg's own ship steps, drones, and `borg-notifyd`.

### Canary list

The native names borg depends on today, from the overlap grep and the blind review: `CronCreate`, `SendMessage`, `ListAgents`, `SubagentHandback` and the SubagentStop payload's `last_assistant_message`, `PreCompact`, PreToolUse `timeout`, statusline `rate_limits`, `--bare`, `--max-budget-usd`, `--resume`, `claude plugin eval`, the Workflow tool, Agent `model` and `effort`, `/simplify`, `/code-review`.

## Per-feature decisions

Each row gives what the feature is (with its official source), the borg component it overlaps, a review, a test that would confirm the call, and the decision with a one-line reason. Row IDs match the inventories: `T1-NN` in [tracks/t1-claude-code-inventory.md](tracks/t1-claude-code-inventory.md), `T2-NN` in [tracks/t2-platform-inventory.md](tracks/t2-platform-inventory.md). Doc links point to `https://code.claude.com/docs/en/<page>` unless written in full.

Four checks ran on 2026-12-03 and are cited in rows as observed facts:

- **Overlap grep.** Every native feature name in the probe list, counted across `skills agents hooks lib bin borg_core evals scripts borg.zsh drone.zsh`. Non-zero counts: statusline 54, CronCreate 31, SubagentStop 26, PreCompact 20, `--max-budget-usd` 18, `--bare` 14, `/simplify` 12, SendMessage 11, `/ship` 8 (test fixture strings, not the command), `rate_limits` 7, `plugin eval` 6, `advisor` 6 (the word "advisory"), ToolSearch 4, ListAgents 3, `security-review` 2, TodoWrite 1, TaskCreate 1, LSP 1. Every other name in the probe list: 0. `SubagentHandback` was not in the probe list; the blind review found borg parses it (T1-22).
- **Churn grep.** Shipped code (`skills agents hooks lib bin borg_core`) names none of TaskOutput, TodoWrite, TeamCreate, `/ultraplan`, `subagentStatusLine`, `/output-style`, `isolation: worktree|remote`, `/routines` or the agent-teams env var.
- **Guard failure mode.** `scripts/build-plugin.sh` sets `timeout` (5 to 15 s) on hooks and sets `onFailure` nowhere.
- **Flag check.** `claude --help` on the installed 2.1.326 lists `--bg`, `--bare`, `--cloud`, `--max-budget-usd`, `--remote-control`, `--teleport` and `--worktree`, and does not list `--channels`, which the docs hide on purpose while channels are a research preview.

Rows that depend on a Team or Enterprise plan use the plan `claude auth status` reported on 2026-12-03: an individual Max plan. If that changes, re-run T2-01 to T2-04, T2-11 and T2-28.

### Replace (0)

No native feature does the whole job of a borg component today. The draft had three replace rows, and the blind review moved all three with evidence from borg's own files: `/skill-doctor` covers only part of the usage directive's AC4 (now T1-11, extend), borg-reviewer also serves Cortex, which has no `/code-review` (now T1-51, extend), and the 2026-09-10 research had already rejected Remote Control for the cross-machine job because containers and host cannot see each other (now T2-12, keep).

### Extend (34)

- **T1-01 Core tools**: Read, Write, Edit, Glob, Grep, Bash, WebFetch, WebSearch under permission rules ([tools-reference](https://code.claude.com/docs/en/tools-reference)). Overlap: `bash-guard.sh`, `borg-prefer-tool-log.sh`, the prefer-tool extension. Review: borg adds policy on top of the native tools and replaces none of them. Test: pipe a recorded PreToolUse Bash payload with a banned shape into `hooks/bash-guard.sh`; pass if it exits 2. **Decision: extend.** Guards stay as policy on native tools.
- **T1-03 Background tasks and TaskStop**: Ctrl+B, `/tasks`, TaskStop; output read from a file since TaskOutput's removal in 2.1.277 ([interactive-mode](https://code.claude.com/docs/en/interactive-mode)). Overlap: nanoprobes run as background Agent calls; `borg-resume-hook.sh` watches them. Review: borg already relies on native background agents, and the churn grep shows the TaskOutput removal missed borg. Test: the churn grep stays at zero for `TaskOutput`, and a background nanoprobe still logs to `agents.jsonl`. **Decision: extend.** Already built on it.
- **T1-08 Slash commands**: built-in commands, queueing, up to six stacked skills ([commands](https://code.claude.com/docs/en/commands)). Overlap: every borg skill is a slash command. Review: the `borg-` prefix avoids the reserved-name collisions that forced gstack to rename its `/ship` (T4). Test: compare `ls skills` with the bundled command list; pass if no name collides. **Decision: extend.** Keep the prefix rule.
- **T1-09 Skills**: `SKILL.md` packages with frontmatter, hot reload, MCP skills in beta ([skills](https://code.claude.com/docs/en/skills)). Overlap: all borg skills. Review: the most portable layer; Cortex reads `.claude/skills` with name, description and tools (T3 c); non-standard keys break other harnesses and the listing truncates at 1,536 characters. Test: the triggers eval passes in both CLIs, and a lint rejects non-standard frontmatter on Cortex-bound skills. **Decision: extend.** Skills stay borg's main portable surface.
- **T1-11 `/skill-doctor`**: per-skill context cost and use; the docs say v2.1.252, the changelog 2.1.261 ([commands](https://code.claude.com/docs/en/commands)). Overlap: AC4 of the 2026-12-03 usage-panel directive, which measures SessionStart output, each hook's additionalContext and the skill and agent listing, capped by `tests/context_budget.bats`. Review: `/skill-doctor` covers the skill listing only and is interactive, so it feeds one part of AC4 and the bats cap stays the automated check. Test: its per-skill numbers for `borg-collective:*` agree with the AC4 evidence file's listing size within 10%. **Decision: extend.** Use it for the skill part of AC4.
- **T1-12 Plugins and marketplaces**: package skills, agents, hooks, MCP, workflows, themes and monitors; `claude plugin validate` ([plugins/overview](https://code.claude.com/docs/en/plugins/overview)). Overlap: `scripts/build-plugin.sh`, the marketplace mirror, `borg setup`. Review: borg already ships as a plugin; plugin agents ignore their `hooks`, `permissionMode` and `mcpServers` keys (T3 b), and borg's CLIs run from source by design. Test: `claude plugin validate` on every release build. **Decision: extend.** Already built on it.
- **T1-13 `claude plugin eval`**: scored, reproducible plugin evals with JSON and HTML reports, since 2.1.269 ([plugin-evals](https://code.claude.com/docs/en/plugin-evals)). Overlap: borg's eval tiers; `evals/link-next/live.sh` already calls it. Review: Claude side only, billed per run, no Cortex equivalent. Test: run it on the triggers suite; pass if verdicts match the bats tier. **Decision: extend.** Use it for Claude-side behavior evals; keep borg's ledger and Cortex evals.
- **T1-14 Mods**: JavaScript or TypeScript plugin handlers that draw panes and bands, guard tools and notify, since 2.1.287 ([mods/overview](https://code.claude.com/docs/en/plugins/mods/overview)). Overlap: `borg-statusline`, the board, nudges. Review: an in-session surface for the board, which suits a user who works inside Claude sessions; Cortex cannot run mods and they are one month old. Test: a minimal mod renders `borg link --brief` in a band on 2.1.326 with no prompt lag. **Decision: extend.** Trial a board band; hooks stay the Cortex path.
- **T1-18 Hooks**: 34 events and 5 handler types ([hooks](https://code.claude.com/docs/en/hooks)). Overlap: all borg hooks. Review: borg is built on hooks. A PreToolUse hook that times out does not block the tool call, and borg's PreToolUse guards set 5 or 10 second timeouts with no `onFailure`. That matches `borg-dispatch-guard.sh`'s written contract ("fail OPEN. A guardian problem must NEVER wedge dispatch"). `onFailure: block` (2.1.295) would turn any guard error under `set -euo pipefail` into a blocked tool, and on `borg-verifier-guard.sh`, which matches every Bash call in every session, a hang would block all Bash. Context output is capped at 10,000 characters. Test: time each PreToolUse guard over a day of recorded payloads; pass if the 99th percentile stays under a fifth of its timeout. **Decision: extend.** Keep fail-open as designed and keep the guards fast; no `onFailure` change.
- **T1-19 Custom subagents**: `.claude/agents` definitions with frontmatter ([sub-agents](https://code.claude.com/docs/en/sub-agents)). Overlap: borg's six agents. Review: already built on it; Cortex reads four frontmatter keys and ignores `effort` (T3 d). Test: `tests/agent_frontmatter.bats` plus the cortex-agents eval. **Decision: extend.**
- **T1-22 SubagentHandback**: in auto mode a subagent returns its final report through a classifier-reviewed tool call, since 2.1.271 ([tools-reference](https://code.claude.com/docs/en/tools-reference)). Overlap: `hooks/borg-nanoprobe-log.sh` recovers a nanoprobe's summary from the `SubagentHandback` tool input when the last message has no text, and four files under `evals/agent-gates` name it. Review: borg already depends on its payload shape; the overlap grep missed it because the name was not in the probe list. Test: after a handback, the newest `agents.jsonl` line has a non-empty summary. **Decision: extend.** Add it to the canary list.
- **T1-24 Dynamic workflows**: the Workflow tool runs a JavaScript script that orchestrates subagents; `/workflows` ([workflows](https://code.claude.com/docs/en/workflows)). Overlap: nanoprobe waves, `borg-workflow-model-guard.sh`, `borg-dispatch-guard.sh`. Review: the right tool for deterministic fan-out inside one session; a run does not survive session exit and scripts get no shell (T3 e), so `borg.resume-watch` stays. Test: a workflow with one unpinned `agent()` is denied by the model guard, and the pinned version runs. **Decision: extend.** Waves run as workflows under borg's guards.
- **T1-25 Cross-session messaging**: SendMessage and ListAgents, on one machine, across machines through Remote Control, and to cloud sessions, since 2.1.224; scripts and hooks can post into a session's inbox socket ([cross-session-messaging](https://code.claude.com/docs/en/cross-session-messaging)). Overlap: `borg-resume`, `lib/borg/resume-prompt.sh` and `borg-link-down.sh` already call SendMessage; `bin/borg-vinculum-watch` delivers into tmux panes with `send-keys`. Review: host to host works, and "a session inside a container and a session on the host can't reach each other," but two sessions inside the same container can. A busy session reads messages between tool calls; messages the inbound default holds, because the two sessions' permission modes differ, drop after `dialogExpiry` (5 minutes by default; it can be set to never). Test: inside one drone, a script posts a vinculum message to the session's inbox socket; pass if the idle session acts on it with no `send-keys`. **Decision: extend.** SendMessage for host sessions; trial the inbox socket as vinculum's in-container delivery leg; vinculum's log stays the source.
- **T1-27 `/batch`**: splits a large change into 5 to 30 units run as parallel worktree agents after plan approval ([commands](https://code.claude.com/docs/en/commands)). Overlap: nanoprobe fan-out for mechanical single-repo changes. Review: good for a rote split in one repo; it lacks the stack-manifest rows, model pins and verifier gate borg adds to directive waves. Test: run `/batch` on a rote rename in a scratch repo; pass if `borg-agent-model-guard.sh` sees and pins each spawned agent. **Decision: extend.** Use it for single-repo mechanical splits; directive waves stay nanoprobes.
- **T1-28 Sessions**: `--resume`, `--name`, `/branch`, `/btw`, `/recap`, `/export` ([sessions](https://code.claude.com/docs/en/sessions)). Overlap: `borg-resume` relaunches with `claude --resume`; the arrival brief. Review: borg already drives native resume, and `/recap` could seed the arrival brief. Test: stop a session at a simulated limit; pass if the resume watcher relaunches the same session ID. **Decision: extend.**
- **T1-30 Context and compaction**: `/context`, `/compact`, auto-compact, PreCompact and PostCompact hooks ([context-window](https://code.claude.com/docs/en/context-window)). Overlap: `borg-precompact-checkpoint.sh`, `large-output-nudge.sh`. Review: already built on PreCompact. Test: run `/compact`; pass if a new file lands in `.borg/checkpoints/`. **Decision: extend.**
- **T1-31 Instruction memory**: CLAUDE.md at every scope, `.claude/rules/`, AGENTS.md, `/memory` ([memory](https://code.claude.com/docs/en/memory)). Overlap: the imported borg-managed rules, nested CLAUDE.md files, `docs/agents/`. Review: already built on it; whether the Cortex CLI reads CLAUDE.md or AGENTS.md is unverified (T3). Test: a Cortex session quotes a sentinel line planted in AGENTS.md. **Decision: extend.**
- **T1-32 Auto memory**: per-project memory directory indexed by MEMORY.md, since 2.1.59 ([memory](https://code.claude.com/docs/en/memory)). Overlap: borg uses it as the fact store since the cairn decommission; `borg-memory-read-log.sh` and `bin/borg-memory-gate` measure reads; `.borg/checkpoints/` carry handoffs. Review: memory is machine-local, loads 200 lines or 25 KB, cannot be switched on in background or Claude-spawned sessions, and is not loaded into non-fork subagents (T3 f), so it cannot carry handoffs. Test: start a `--bg` session and ask for a MEMORY.md line; the call holds if it cannot quote it while a SessionStart checkpoint shows. **Decision: extend.** Memory for facts, checkpoints for handoffs.
- **T1-33 Permission rules**: allow, ask and deny per tool, with per-subcommand Bash matching ([permissions](https://code.claude.com/docs/en/permissions)). Overlap: the global allow list `borg setup` manages, borg's Bash rules, `scout-readonly-guard.sh`. Review: per-subcommand matching is why borg's plain-command rules work; per-agent read-only Bash cannot be written as a rule, so the scout guard stays. Test: a `git status; ls` chain runs with no prompt. **Decision: extend.**
- **T1-34 Permission modes and plan mode**: default, acceptEdits, plan, auto, dontAsk, bypass; EnterPlanMode and ExitPlanMode ([permission-modes](https://code.claude.com/docs/en/permission-modes)). Overlap: `borg-plan`, `borg-cortex-plan.sh`, `borg-plan-promote.sh`. Review: already built on plan mode in both CLIs. Test: the Cortex ExitPlanMode exit-2 gate and the Claude plan-mode trigger eval both pass. **Decision: extend.**
- **T1-35 Auto mode**: a classifier approves or blocks each action ([permission-modes](https://code.claude.com/docs/en/permission-modes)). Overlap: borg's guard hooks. Review: a classifier is probabilistic; Anthropic's own guidance is "If a rule must hold every time, make it a hook rather than a prompt instruction" (T4 rule 4). Test: in auto mode, a command `bash-guard.sh` blocks stays blocked. **Decision: extend.** Auto mode cuts prompts; hooks keep the invariants.
- **T1-37 Worktrees**: `--worktree`, EnterWorktree and ExitWorktree, WorktreeCreate and WorktreeRemove hooks ([worktrees](https://code.claude.com/docs/en/worktrees)). Overlap: borg's worktree root under `~/.local/state/borg/worktrees`, `borg reap-worktrees`. Review: a WorktreeCreate hook can put native `-w` worktrees in borg's layout so the reaper sees them; open issues report a destroyed `.git` on cleanup (#48927) and the wrong repo locked (#83454). Test: with the hook set, `claude -w probe` lands under borg's worktree root and the reaper lists it. **Decision: extend.** Trial for interactive `-w` sessions; nanoprobes keep their own worktrees (T1-20).
- **T1-38 Safe mode and bare mode**: `--safe-mode`; `--bare` skips hooks, plugins and skills ([cli-reference](https://code.claude.com/docs/en/cli-reference)). Overlap: borg's trigger and lifecycle evals already run `--bare`. Review: `--bare` is announced as the future `-p` default (T3 k), which would drop borg hooks from every headless run that needs them. Test: `claude -p` with the borg plugin emits a SessionStart hook event in stream-json. **Decision: extend.** Keep `--bare` where hooks must not fire; put the `-p` default on the canary.
- **T1-39 Model selection**: `/model`, aliases, allowlists, fallback model ([model-config](https://code.claude.com/docs/en/model-config)). Overlap: `borg-agent-model-guard.sh`, `borg-workflow-model-guard.sh`, the default model in `lib/claude.zsh`. Review: native selection under borg's pins. Test: the model-guard cases deny an unpinned Agent call. **Decision: extend.**
- **T1-40 Effort and ultracode**: `/effort`, `--effort`, the ultracode toggle, `effort` frontmatter ([model-config](https://code.claude.com/docs/en/model-config)). Overlap: agent `effort` frontmatter; `borg-dispatch-guard.sh` on Workflow calls. Review: ultracode plans a workflow per task, which multiplies spend, and the dispatch guard already covers Workflow; Cortex ignores `effort`. Test: an `ultracode` prompt at 92% usage is vetoed. **Decision: extend.**
- **T1-46 Session cron tools**: CronCreate, CronList, CronDelete; 50 per session, restored on resume; recurring tasks expire after 30 days from 2.1.330 and after 7 on the installed 2.1.326 ([scheduled-tasks](https://code.claude.com/docs/en/scheduled-tasks)). Overlap: `borg-resume` schedules its in-session resume with CronCreate; `borg.resume-watch` is the launchd backstop. Review: session-scoped, so launchd stays for jobs that must fire with no session open. Test: the orchestrator-skills eval traces RS2 and RS4 show CronCreate scheduling the resume. **Decision: extend.** Already built on it.
- **T1-47 `/goal`**: a completion condition Claude keeps working toward across turns; works with `-p` ([goal](https://code.claude.com/docs/en/goal)). Overlap: locked acceptance criteria from `borg-plan`; nanoprobe stop conditions. Review: a nanoprobe could take its acceptance criterion as a goal; borg's bounded-termination rule needs a turn cap beside it. Test: a nanoprobe with goal "`bats tests/x.bats` passes" and `maxTurns: 30` stops at pass or at the cap. **Decision: extend.** Trial goals from locked criteria, always capped.
- **T1-48 AskUserQuestion with previews**: multiple choice with per-option previews ([tools-reference](https://code.claude.com/docs/en/tools-reference)). Overlap: borg's rule that every user decision goes through AskUserQuestion, in rounds of four. Review: already built on it. Test: a skill eval asserts triage emits AskUserQuestion with previews. **Decision: extend.**
- **T1-51 `/code-review` (local)**: reviews a diff, PR, branch or path at low to max effort; in a terminal it runs as a forked subagent and reports findings as text ([code-review-local](https://code.claude.com/docs/en/code-review-local)). Overlap: borg-reviewer when pointed at a code diff (it has no Bash, and a past "read this diff" run reviewed the wrong scope). Review: native review reads the real diff, but `borg setup` also installs borg-reviewer into Cortex, which has no `/code-review`. Test: run `/code-review medium <PR>` on a merged PR whose bug was fixed later; pass if it reports that bug. **Decision: extend.** In Claude Code, diff review goes to `/code-review`; borg-reviewer keeps proposals and the Cortex side; borg-verifier stays the merge gate.
- **T1-52 `/simplify`**: cleanup-only review that applies its fixes ([commands](https://code.claude.com/docs/en/commands)). Overlap: borg's pre-commit nudge to run it. Review: borg already delegates cleanup to it; it has been renamed or repurposed four times since 2.1.63 (T4). Test: the canary confirms `/simplify` still resolves after each upgrade. **Decision: extend.**
- **T1-55 Settings system**: `settings.json` scopes, `/config`, env vars ([settings](https://code.claude.com/docs/en/settings)). Overlap: `borg setup` writes global settings; the imported borg-managed rules. Review: already built on it. Test: `jq '.hooks' ~/.claude/settings.json` holds no hook the plugin also registers, so nothing fires twice. **Decision: extend.**
- **T1-56 Status line**: a script that receives JSON with cost and rate-limit fields ([statusline](https://code.claude.com/docs/en/statusline)). Overlap: `bin/borg-statusline` and `lib/borg/usage-parse.sh` read `rate_limits`. Review: the only programmatic per-session usage feed (T3 i), with several open bugs on `rate_limits`. Test: feed a recorded statusline JSON to `bin/borg-statusline`; pass if its percentage matches `/usage` within one point. **Decision: extend.** It stays the ledger's live input.
- **T1-62 Headless and print mode**: `-p`, stream-json, `--max-budget-usd`, `--json-schema` ([headless](https://code.claude.com/docs/en/headless)). Overlap: borg's live evals pass `--max-budget-usd`; debriefs run headless. Review: already built on it; the `--bare` default risk sits under T1-38. Test: an eval with `--max-budget-usd 0.05` stops and reports the cap. **Decision: extend.**
- **T2-07 Claude Code GitHub Actions**: `anthropics/claude-code-action@v1` runs Claude Code in CI on mentions, events or cron; a subscription OAuth token is supported ([github-actions](https://code.claude.com/docs/en/github-actions)). Overlap: borg's live eval tier, which rots while CI runs offline only; `borg.eval-sweep`. Review: a scheduled job could run the cheapest live evals on the GitHub-hosted runners borg already uses; Cortex evals stay local; the token is a personal credential in a public repository's secrets. Test: a `workflow_dispatch` job runs one live trigger eval with a $0.10 cap and posts the verdict. **Decision: extend.** Trial for the Claude live tier.

### Keep (22)

- **T1-05 Monitor**: a background command or WebSocket that feeds lines back as events; plugins can ship monitors ([tools-reference](https://code.claude.com/docs/en/tools-reference)). Overlap: `borg.pr-watch` and `borg.cortex-wake` under launchd. Review: session-scoped, and plugin monitors do not start under `-p` (T3 b). Test: start a Monitor on `gh pr checks --watch`, exit, then `pgrep -f 'gh pr checks'` finds nothing. **Decision: keep.** Watchers must outlive the session.
- **T1-15 Marketplace utility plugins**: `session-report` and the automation recommender ([anthropic-marketplaces](https://code.claude.com/docs/en/plugins/anthropic-marketplaces)). Overlap: `borg spend`, which reads the same transcripts. Review: session-report is a one-shot HTML report, not a ledger the guards can read, and has no Cortex side. Test: same-day totals from `/session-report` and `borg spend` agree within 5%. **Decision: keep.** session-report for audits, borg's ledger for enforcement.
- **T1-17 Channels**: `--channels` lets MCP servers push events into a running session; research preview since 2.1.80 ([channels](https://code.claude.com/docs/en/channels)). Overlap: `bin/borg-vinculum-watch`. Review: a custom channel server needs `--dangerously-load-development-channels` during the preview, and the flags are hidden from `--help` by design; the GA inbox socket (T1-25) covers the same delivery need first. Test: each canary run re-checks the channels page for the preview label. **Decision: keep.** vinculum stays; revisit channels at GA.
- **T1-20 Agent spawn options**: per-call `model`, `effort`, `background` and `isolation: worktree` ([sub-agents](https://code.claude.com/docs/en/sub-agents)). Overlap: nanoprobe-managed worktrees, the reaper. Review: native isolation needs a git working directory and covers only the launch repo (T3 d); borg recorded hard failures when the Queen's directory is not a git repo; `isolation: remote` is undocumented. Test: from a non-git directory, an Agent call with `isolation: worktree` for another repo fails. **Decision: keep.** Nanoprobes keep their own worktrees.
- **T1-21 Forked subagents**: inherit the whole conversation; the default in `-p` and the SDK since 2.1.302 ([sub-agents](https://code.claude.com/docs/en/sub-agents)). Overlap: the lean-agent-waves rule to spawn fresh agents. Review: a fork carries the parent's context, the cost that directive is cutting, and with fork mode on a parent cannot wait on a non-fork subagent (T3 d). Test: run one scout brief as a fork and as a fresh `borg-scout`; compare tokens. **Decision: keep.** Fresh agents stay the default.
- **T1-23 Agent teams**: a lead and teammates on a shared task list; experimental ([agent-teams](https://code.claude.com/docs/en/agent-teams)). Overlap: the Queen and nanoprobes. Review: research preview; TeamCreate and TeamDelete were removed in 2.1.178 after a tool had rebuilt on them (T4); borg's 2026-05-23 research chose isolated subagents. Test: the churn grep for `TeamCreate` and the teams env var stays at zero. **Decision: keep.**
- **T1-26 Agent view and background sessions**: `claude agents`, `--bg`, `/fork`, `claude attach`; research preview ([agent-view](https://code.claude.com/docs/en/agent-view)). Overlap: the `borg link` board, drone windows, `borg-switch`. Review: lists local Claude sessions; nothing shows it sees Cortex or container sessions. Test: with a drone session running, `claude agents` on the host; the call holds if it is missing. **Decision: keep.**
- **T1-36 Sandboxed Bash**: OS-level filesystem and network isolation for Bash ([sandboxing](https://code.claude.com/docs/en/sandboxing)). Overlap: drones. Review: the sandbox limits what Bash touches but gives no per-project toolchain or Compose services, which is what drones exist for. Test: in sandbox mode on the host, `which node` resolves to the host install. **Decision: keep.** Drones stay the isolation unit.
- **T1-43 `/usage` panel**: session cost, plan limits, "What's contributing", Loops, one-step warnings ([costs](https://code.claude.com/docs/en/costs)). Overlap: `borg spend`, `borg-usage-watch`, `borg-dispatch-guard.sh`. Review: a human view with no export, covering this machine only (T3 i); guards need a number a script can read. Test: `claude -p "/usage" --output-format json`; the call holds if no breakdown fields come back. **Decision: keep.** `/usage` diagnoses; borg's ledger enforces.
- **T1-45 `/loop` and ScheduleWakeup**: a fixed or self-paced prompt loop ([scheduled-tasks](https://code.claude.com/docs/en/scheduled-tasks)). Overlap: launchd jobs. Review: dies with the session (T3 g). Test: start `/loop 5m` writing a marker, close the session, and no new markers appear. **Decision: keep.** launchd owns durable schedules.
- **T1-49 PushNotification**: a model-sent desktop or phone notification ([tools-reference](https://code.claude.com/docs/en/tools-reference)). Overlap: `bin/borg-notifyd` (macOS notification when a repository turns to waiting), `notify.sh`, `borg-notify.sh`. Review: fires only when the model chooses to; borg's notifications fire on state change across repositories, every time. Test: leave a permission prompt pending; `borg-notify.sh` fires and the transcript shows no PushNotification call. **Decision: keep.**
- **T1-59 Output styles**: system-prompt personas fixed at session start ([output-styles](https://code.claude.com/docs/en/output-styles)). Overlap: the always-on `adhd-guardrails` skill. Review: the 2026-08-31 research found adherence varies, and a skill also loads in Cortex. Test: A/B ten scope-creep prompts with the guardrails as a skill and as an output style; count pushbacks. **Decision: keep.**
- **T2-05 `/ship` and `/steward`**: commit, push, open the PR, review, then watch up to seven days fixing checks and comments; v2.1.330 or later, plan usage ([ship-command](https://code.claude.com/docs/en/ship-command)). Overlap: `borg-assimilate`, nanoprobe ship steps, `borg.pr-watch`, and the lean-agent-waves goal of moving routine ship steps out of agent turns. Review: the watch exists to run the automatic fix rounds borg's merge bar rules out (89% of blocking findings in measured rounds were fix-induced), and the installed CLI is 2.1.326. Hooks and ask rules do reach the watch's other commands, so the loop could be throttled, but the docs say tool hooks such as PreToolUse do not run on `/ship`'s own commit and push or on the `gh` and `git` commands Claude Code runs itself, so `bash-guard.sh` and `pre-commit-remind.sh` never see the ship step. Test: on 2.1.330 or later, run `/ship` on a docs-only branch with a PreToolUse logger and one planted review comment; the call holds if the logger has no line for the ship step's `git push` and the watch pushes a fix with no prompt. **Decision: keep.** borg's ship steps stay; diff review already goes to `/code-review` (T1-51).
- **T2-06 Ultrareview**: a cloud fleet of reviewers; 3 free runs, then about $5 to $25 each ([ultrareview](https://code.claude.com/docs/en/ultrareview)). Overlap: borg-verifier, `borg-collective-review`. Review: 4 to 20 times the $1.25 per PR baseline in the lean-agent-waves directive; it exits 0 with or without findings and its comment is not an approval (T3 j). Test: spend one free run on a PR borg-verifier passed; compare findings and cost. **Decision: keep.** The verifier stays the gate; ultrareview on request.
- **T2-09 Cloud sessions**: sessions on Anthropic VMs, `--cloud`, `--teleport` ([claude-code-on-the-web](https://code.claude.com/docs/en/claude-code-on-the-web)). Overlap: drones. Review: a fresh clone with no Compose services and no Cortex. Test: `claude --cloud` on a drone project, then `docker compose up`; the call holds if services do not start. **Decision: keep.** Drones stay; cloud only for repo-only chores.
- **T2-10 Auto-fix pull requests (cloud)**: a cloud session fixes CI failures and review comments as they arrive ([claude-code-on-the-web](https://code.claude.com/docs/en/claude-code-on-the-web)). Overlap: `borg.pr-watch`, the merge bar. Review: automatic fixes to review comments are the fix-round pattern borg measured as mostly fix-induced, and they run in a cloud clone where borg's plugin guards are not installed. Test: the T2-05 hook-logger test, run against a cloud session. **Decision: keep.** Same reason as T2-05.
- **T2-12 Remote Control**: drive a local session from the web, a phone or another computer; server mode runs up to 32 sessions; the local process must keep running ([remote-control](https://code.claude.com/docs/en/remote-control)). Overlap: the 2026-09-10 plan for a durable cross-machine log on the drone host (Option G), not yet built. Review: that research already weighed SendMessage over Remote Control and killed it because "container sessions and host sessions on the same box cannot see each other," and the cross-session docs still say so. Test: start a drone session with `--remote-control` and message it from a second machine; if it arrives, re-open Option G, and if not, the call holds. **Decision: keep.** Option G stays the plan, pending that test.
- **T2-13 Projects**: one coordinating conversation that splits work into parallel cloud threads; beta since 2026-09-17 ([claude-projects](https://code.claude.com/docs/en/claude-projects)). Overlap: the Queen, `borg link`, directives. Review: the closest native match to the Queen, but threads default to the cloud (no drones, no Cortex) and it draws the plan faster. Test: one Project on one drone repo with a local thread; can it run `drone exec` and read `.borg/checkpoints/`? **Decision: keep.** Re-test at GA.
- **T2-14 Cloud scheduled tasks**: saved prompts run on a schedule, an API call or GitHub events; research preview; formerly routines ([routines](https://code.claude.com/docs/en/routines)). Overlap: launchd jobs. Review: no local files or containers, hourly at most (T3 g). Test: a task that runs `borg link --brief` fails for lack of borg state. **Decision: keep.**
- **T2-21 Claude Duet**: a proactive agent app that surfaces what needs attention; research preview, waitlist ([claude-duet](https://claude.com/resources/articles/claude-duet)). Overlap: `borg next`, `borg link`. Review: the same job as borg's attention surface, with no evidence it sees repositories, containers or Cortex. Test: once access opens, compare its morning list with `borg link --brief` on the same day. **Decision: keep.**
- **T2-30 Claude Agent SDK**: Claude Code's loop as a library; API-key billing ([agent-sdk/overview](https://code.claude.com/docs/en/agent-sdk/overview)). Overlap: borg's shell and Python orchestration. Review: rebuilding on the SDK moves spend to API rates. Test: price one week of the spend ledger at API rates against the plan. **Decision: keep.**
- **T2-40 Plans, usage credits, analytics and admin APIs** ([costs](https://code.claude.com/docs/en/costs)). Overlap: `borg spend`, `borg-usage-watch`, `borg-dispatch-guard.sh`. Review: the analytics APIs are Enterprise or Console only; a usage-credit spend limit is a cheap backstop for separately billed agents. Test: call the Usage and Cost Analytics API with the personal account; the call holds if access is refused. **Decision: keep.** Set a usage-credit spend limit as a backstop.

### Not applicable (48)

Each test is the overlap grep: the named terms return 0, or only the stray hits noted.

- **T1-02 LSP code intelligence** ([tools-reference](https://code.claude.com/docs/en/tools-reference)). Overlap: none. Review: no borg concern. Test: `LSP` has 1 stray hit. **Not applicable:** borg does not look up symbols or definitions.
- **T1-04 Task list tools** ([tools-reference](https://code.claude.com/docs/en/tools-reference)). Overlap: none; directives are durable files, the task list is per session. Review: TodoWrite is gated off on newer models (2.1.233). Test: TodoWrite and TaskCreate appear once each, outside shipped code. **Not applicable.**
- **T1-06 Code Mode** ([code-mode](https://code.claude.com/docs/en/code-mode)). Overlap: none. Review: experimental and opt-in. Test: 0 hits. **Not applicable.**
- **T1-07 Tool search and deferred tools** ([mcp](https://code.claude.com/docs/en/mcp)). Overlap: none; it is automatic. Review: no borg action. Test: ToolSearch has 4 mentions, none a dependency. **Not applicable.**
- **T1-10 Bundled skills** ([commands](https://code.claude.com/docs/en/commands)). Overlap: covered per skill in T1-27, T1-51, T1-52 and T1-54. Review: the `borg-` prefix avoids collisions. Test: see T1-08. **Not applicable** as a family.
- **T1-16 MCP client** ([mcp](https://code.claude.com/docs/en/mcp)). Overlap: none since cairn was retired. Test: 0 hits for `mcpServers` and `.mcp.json`. **Not applicable.**
- **T1-29 Checkpoints and rewind** ([checkpointing](https://code.claude.com/docs/en/checkpointing)). Overlap: the name only; native rewind undoes within a session, borg checkpoints hand off between sessions. Test: after a restart, `/rewind` lists only the current session. **Not applicable.**
- **T1-41 Fast mode** ([fast-mode](https://code.claude.com/docs/en/fast-mode)). Overlap: none. Test: 0 hits. **Not applicable.**
- **T1-42 Advisor tool** ([advisor](https://code.claude.com/docs/en/advisor)). Overlap: none; the 6 hits are the word "advisory". Test: grep. **Not applicable:** experimental.
- **T1-44 `/insights`, `/team-onboarding`, `/powerup`** ([commands](https://code.claude.com/docs/en/commands)). Overlap: none; one-off reports with no per-repo spend. Test: 0 hits. **Not applicable.**
- **T1-50 SendFeedback and EndConversation** ([tools-reference](https://code.claude.com/docs/en/tools-reference)). Overlap: none. Test: 0 hits. **Not applicable.**
- **T1-53 `/security-review`** ([commands](https://code.claude.com/docs/en/commands)). Overlap: none; borg has no security scanner. Test: 2 prose mentions. **Not applicable.**
- **T1-54 `/run`, `/verify`, `/run-skill-generator`** ([skills](https://code.claude.com/docs/en/skills)). Overlap: none; they drive a running app, which borg projects do inside drones, and borg-verifier is a merge gate. Test: 0 hits. **Not applicable.**
- **T1-57 Keybindings** ([keybindings](https://code.claude.com/docs/en/keybindings)). Overlap: none; tmux bindings are separate. **Not applicable.**
- **T1-58 Themes** ([terminal-config](https://code.claude.com/docs/en/terminal-config)). Overlap: none. **Not applicable.**
- **T1-60 Terminal UI modes** ([fullscreen](https://code.claude.com/docs/en/fullscreen)). Overlap: none. **Not applicable.**
- **T1-61 Voice dictation** ([voice-dictation](https://code.claude.com/docs/en/voice-dictation)). Overlap: none. **Not applicable.**
- **T1-63 IDE integrations** ([vs-code](https://code.claude.com/docs/en/vs-code)). Overlap: none; the editor is Neovim. **Not applicable.**
- **T1-64 Deep links** ([deep-links](https://code.claude.com/docs/en/deep-links)). Overlap: none today. Review: board links that open a session are possible later. Test: 0 hits for `claude-cli://`. **Not applicable.**
- **T2-01 Claude Ship** ([claude-ship](https://code.claude.com/docs/en/claude-ship)). Overlap: the PR flow, if it were available. Review: Team and Enterprise only, billed to usage credits. Test: organization settings show no Claude Ship toggle. **Not applicable** on an individual plan; the local `/ship` is T2-05.
- **T2-02 Code Review for GitHub** ([code-review](https://code.claude.com/docs/en/code-review)). Same plan gate as T2-01. **Not applicable.**
- **T2-03 PR Steward** ([pr-steward](https://code.claude.com/docs/en/pr-steward)). Same plan gate; the local `/steward` is T2-05. **Not applicable.**
- **T2-04 Claude Approvals** ([approvals](https://code.claude.com/docs/en/approvals)). Same plan gate; it would overlap the verifier merge bar. **Not applicable.**
- **T2-08 Claude Security** ([claude-security](https://code.claude.com/docs/en/claude-security)). Overlap: none. **Not applicable.**
- **T2-11 Cloud and self-hosted environments** ([self-hosted-environments](https://code.claude.com/docs/en/self-hosted-environments)). Overlap: none while cloud sessions are kept out (T2-09); self-hosted needs Team or Enterprise. **Not applicable.**
- **T2-15 Desktop app** ([desktop](https://code.claude.com/docs/en/desktop)). Overlap: none; borg lives in the terminal, and Desktop scheduled tasks skip runs while the machine sleeps. **Not applicable.**
- **T2-16 Mobile app and Dispatch** ([mobile](https://code.claude.com/docs/en/mobile)). Overlap: none beyond T2-12, whose phone client it is; Dispatch is retiring. **Not applicable.**
- **T2-17 IDE extensions** ([vs-code](https://code.claude.com/docs/en/vs-code)). Same as T1-63. **Not applicable.**
- **T2-18 Claude in Chrome** ([chrome](https://code.claude.com/docs/en/chrome)). Overlap: none. Test: 0 hits. **Not applicable.**
- **T2-19 Computer use** ([computer-use](https://code.claude.com/docs/en/computer-use)). Overlap: none. Test: 0 hits. **Not applicable.**
- **T2-20 Cowork** ([cowork](https://claude.com/docs/cowork/overview)). Overlap: none; a desktop workspace. Test: 0 hits. **Not applicable.**
- **T2-22 Artifacts from Claude Code** ([artifacts](https://code.claude.com/docs/en/artifacts)). Overlap: none; the board is terminal output and pages are reserved for interactive needs. **Not applicable.**
- **T2-23 Artifact runtime capabilities** ([artifacts](https://code.claude.com/docs/en/artifacts)). Same as T2-22. **Not applicable.**
- **T2-24 Artifact comments and Send to Claude** ([artifacts](https://code.claude.com/docs/en/artifacts)). Same as T2-22; a possible later input channel into a session. **Not applicable.**
- **T2-25 Artifact templates and storage** ([support article](https://support.claude.com/en/articles/17153992-what-are-artifacts-and-how-do-i-use-them)). Same as T2-22. **Not applicable.**
- **T2-26 Claude Docs** ([support article](https://support.claude.com/en/articles/16923645-get-started-with-claude-docs)). Overlap: none; directives and checkpoints must live in git. **Not applicable.**
- **T2-27 Claude Design** ([support article](https://support.claude.com/en/articles/14604416-get-started-with-claude-design)). Overlap: none. **Not applicable.**
- **T2-28 Claude Tag** ([claude-tag](https://claude.com/docs/claude-tag)). Overlap: none; Team or Enterprise, and borg has no Slack surface. **Not applicable.**
- **T2-29 Connectors and the MCP directory** ([support article](https://support.claude.com/en/articles/11176164-use-connectors-to-extend-claude-s-capabilities)). Overlap: none. **Not applicable.**
- **T2-31 Claude Managed Agents** ([managed-agents](https://platform.claude.com/docs/en/managed-agents/overview)). Overlap: none; a hosted harness on API billing, while borg's work is local. **Not applicable.**
- **T2-32 Dynamic workflows API** ([release notes](https://platform.claude.com/docs/en/release-notes/overview)). Overlap: none; the in-CLI Workflow tool is T1-24. **Not applicable.**
- **T2-33 Message threads** ([message-threads](https://platform.claude.com/docs/en/build-with-claude/message-threads)). API only. **Not applicable.**
- **T2-34 Memory tool (API)** ([memory-tool](https://platform.claude.com/docs/en/agents-and-tools/tool-use/memory-tool)). API only; CLI memory is T1-32. **Not applicable.**
- **T2-35 Context editing and compaction (API)** ([context-editing](https://platform.claude.com/docs/en/build-with-claude/context-editing)). API only. **Not applicable.**
- **T2-36 Files API and Skills API** ([skills-guide](https://platform.claude.com/docs/en/build-with-claude/skills-guide)). API only; borg skills ship as files. **Not applicable.**
- **T2-37 Batch processing and prompt caching** ([batch-processing](https://platform.claude.com/docs/en/build-with-claude/batch-processing)). API only; CLI caching is automatic. **Not applicable.**
- **T2-38 MCP connector, tunnels, tool runner** ([mcp-connector](https://platform.claude.com/docs/en/agents-and-tools/mcp-connector)). API only. **Not applicable.**
- **T2-39 Computer and browser use API tools** ([computer-use-tool](https://platform.claude.com/docs/en/agents-and-tools/tool-use/computer-use-tool)). API only. **Not applicable.**

### Completeness check

| Source | Inventory rows | Decision rows |
|---|---|---|
| T1 (CLI) | 64 | 64 |
| T2 (platform) | 40 | 40 |
| Total | 104 | 104 |

| Decision | T1 | T2 | Total |
|---|---|---|---|
| Replace | 0 | 0 | 0 |
| Extend | 33 | 1 | 34 |
| Keep | 12 | 10 | 22 |
| Not applicable | 19 | 29 | 48 |

Every row has a source, an overlap, a review or reason, a test and a decision. Not-applicable rows fold the review into the reason and use the overlap grep as their test.

## Options

The options below were generated from the track findings, not from the borg catalog.

### Option A: Native-first rebase

- **What it is:** delete every borg component a native feature covers, even partly, and accept what is lost. borg shrinks to policy hooks, the Cortex install step and drones.
- **How it works:** walk the overlap rows; each borg component with a native counterpart is removed and its callers point at the native feature. Gaps (durable schedules, container messaging) move to cloud scheduled tasks and Remote Control, or go away.
- **Pros:** least code to maintain; borg rides the release pace for free.
- **Cons:** runs into all five hard limits at once; exposed to churn (T4 counted 64 Removed, Deprecated or Unshipped bullets, 32 of them things a plugin could depend on); Cortex loses whatever it cannot read.
- **Key tradeoffs:** gives up shell watchers that read local state with no session open, messaging into drones, and multi-repo worktrees.
- **Feasibility:** Low. T3's five limits each break a daily borg flow.
- **Estimate:** 6 to 10 sessions, mostly deletion and rewiring.
- **Visual:**

```mermaid
flowchart LR
  U[Noah] --> CC[Claude Code natives]
  CC --> Cloud[cloud tasks, Remote Control]
  B[borg: guards + drone only] -.-> CC
```

- **Minimum viable version:** the smallest version that delivers the core value is deleting the three components with clean native equivalents and stopping there.

### Option B: Plugin-only borg

- **What it is:** borg becomes nothing but a Claude Code plugin: skills, agents, hooks, mods, monitors and plugin `bin/`. The shell CLIs and launchd jobs retire, so everything runs inside a session.
- **How it works:** watchers become plugin monitors, the board becomes a mod, schedules become session cron, and `bin/` scripts ship in the plugin.
- **Pros:** one artifact to build and install; matches the habit of working only inside Claude.
- **Cons:** plugin monitors do not start under `-p` and nothing durable survives the session (T3 b, g); plugin agents ignore `hooks` and `permissionMode`; Cortex reads plugins only partly.
- **Key tradeoffs:** concedes every job that must run when no session is open.
- **Feasibility:** Low to medium. Fine for the board and nudges, not for usage-watch or resume-watch.
- **Estimate:** 8 to 12 sessions.
- **Visual:**

```mermaid
flowchart LR
  P[borg plugin] --> S[skills, agents, hooks]
  P --> M[mods, monitors, bin]
  S --> CC[Claude Code session]
  M --> CC
```

- **Minimum viable version:** the smallest version that delivers the core value is a board mod plus plugin `bin/` for the read-only CLIs.

### Option C: Harness-agnostic core

- **What it is:** borg owns orchestration, state, scheduling and messaging in shell and Python, and uses only native features both Claude Code and Cortex support: `SKILL.md`, agents with four frontmatter keys, and the two blocking hook events.
- **How it works:** wherever Claude Code is richer than Cortex, borg builds its own version once and runs it in both. This is how claude-squad, ccmanager and ccusage stayed alive (T4).
- **Pros:** one behavior across harnesses; immune to Claude-only churn.
- **Cons:** rebuilds what Claude Code already gives (SendMessage, CronCreate, statusline feeds); a solo maintainer pays for every line.
- **Key tradeoffs:** concedes the Claude-only gains to keep parity.
- **Feasibility:** High technically, poor on upkeep.
- **Estimate:** ongoing; 2 to 4 sessions per native feature re-implemented.
- **Visual:**

```mermaid
flowchart LR
  B[borg core] --> CC[Claude Code]
  B --> CX[Cortex Code]
  CC -.->|LCD only| B
```

- **Minimum viable version:** the smallest version that delivers the core value is a written lowest-common-denominator contract and a check that fails on Claude-only features.

### Option D: Hosted shift

- **What it is:** move the orchestration onto Anthropic-hosted surfaces. Projects replaces the Queen, cloud sessions and self-hosted environments replace drones, cloud scheduled tasks replace launchd, and Claude Ship takes the PR flow.
- **How it works:** repositories connect to claude.ai; work runs in cloud threads; borg keeps only skills.
- **Pros:** runs with the laptop closed; phone access everywhere.
- **Cons:** Ship and self-hosted environments need Team or Enterprise; cloud threads get a fresh clone with no Compose services; separate billing; Cortex is out entirely; most pieces are beta or research preview (T2).
- **Key tradeoffs:** concedes local containers, Cortex, and cost control.
- **Feasibility:** Low on an individual plan.
- **Estimate:** 10+ sessions, plus a plan change.
- **Visual:**

```mermaid
flowchart LR
  N[Noah] --> PJ[Projects]
  PJ --> T[cloud threads]
  T --> GH[GitHub + Claude Ship]
```

- **Minimum viable version:** the smallest version that delivers the core value is one repo-only chore moved to a cloud scheduled task.

### D3.5 contradiction forge

Two constraints pull against each other. Shedding bespoke code means leaning on native features, while staying working means not leaning on a platform that ships about once a day and that Cortex reads only in part. The ideal final result: borg owns no mechanism code, and nothing breaks when Claude Code changes or when the same skills run in Cortex.

### Option E: Native seams with a canary

- **Separation move:** separation by condition (harness and canary result), with a time separation for maturity (a research preview waits for GA; a GA feature enters as a trial behind the path it would replace).
- **What it is:** each borg capability is a seam. By default the native mechanism does the work under borg's policy. Bespoke code survives only where a documented hard limit applies or Cortex needs it. Every native feature borg depends on is pinned by a canary that runs on each CLI upgrade.
- **How it works:** the per-feature rule above sorts each seam. The canary sits in front of the step that moves the launcher to a new CLI version and runs there: a changelog grep over the dependency list, the offline suite, and three live probes. A red canary holds the upgrade and files the break.
- **Pros:** sheds code where native is proven; keeps the five limits covered; churn shows up as a failing check instead of a broken morning.
- **Cons:** the canary is one more thing to keep alive; trials can pile up.
- **Key tradeoffs:** concedes a slower adoption of previews, and keeps two paths only at the five hard limits.
- **Feasibility:** High. 27 of the 34 extend rows describe code borg already has; the other 7 are new work (T1-11, T1-14, T1-27, T1-37, T1-47, T1-51, T2-07).
- **Estimate:** 1 session for the canary and guard timing, 1 for the two extend actions, then 1 per trial.
- **Visual:**

```mermaid
flowchart LR
  F[native feature] --> C{canary green?}
  C -->|yes| N[native + borg policy]
  C -->|no| K[file break, keep path]
  N --> CX{Cortex needs it?}
  CX -->|yes| S[borg shim]
```

- **Minimum viable version:** the smallest version that delivers the core value is the canary gating the next CLI upgrade.

## Council and dissent

The council weighed options A to E on the draft, before the blind review. Each persona spoke once. The Recommender's scope below includes the fixes the blind review forced.

- **Product Strategist.** Kills D for a reason other than effort: the hosted surfaces leave out Cortex, and Snowflake work in Cortex is half of what borg exists to serve (T3; the T2 plan gates). Warns against A with T4's two cautionary cases, where Agent OS dropped its own task tools before 2.1.233 gated the todo tools off for new models, and oh-my-claudecode rebuilt on Agent Teams before 2.1.178 removed TeamCreate. The real problem is deciding what borg owns, and E answers that one seam at a time instead of all at once.
- **Technical Realist.** B breaks first: plugin monitors do not start under `-p`, plugin agents ignore their `hooks` and `permissionMode` keys, and nothing inside a plugin outlives the session (T3 b, g). C rebuilds SendMessage, CronCreate and the statusline feed to keep parity, which a solo maintainer cannot keep up. E is buildable because most of it already exists.
- **User Advocate.** Noah works inside Claude sessions and wants the fewest moving parts. A and D remove parts but break daily flows (the watchers, the drones). E keeps the parts that hold his boundaries (board, notifications, the usage veto), and its one new part runs at upgrade time rather than in his day.
- **Pragmatist (dissent, logged as a named risk).** Disagrees with E: the canary is new infrastructure, and borg's live evals already rotted once CI went offline-only. A canary nobody runs is worse than none, because it reads as protection. Prefers C's minimum version, a written lowest-common-denominator contract with no code.
- **Recommender.** Picks E, scoped, and answers the dissent head on. The canary runs at the one moment borg controls, the step that moves the launcher to a new CLI, so it cannot be skipped by forgetting; its grep and offline suite cost nothing, and its three live probes are the minimum the blind review showed a grep misses. No fallback code gets written for a native feature ahead of a break; telling borg when one is needed is the canary's whole job. C's contract survives inside E as the Cortex rule for skills and agents (T1-09, T1-19), not as the strategy.

### Blind review

A fresh research-verifier agent saw the problem, the options and Option E, but not the council's reasoning, and tried to refute them as Ideator, Critic and Auditor. It checked 12 claims against official docs and borg's files. The feature facts held; the calls on T2-12, T2-05, T1-51 and T1-11 did not, and it disputed T1-18, T1-22 and T1-17 on borg's own code.

- **Verdict:** revise.
- **Strongest objection (verbatim):** "Option E's first 'do now' item adds `onFailure: block` to every PreToolUse guard, yet borg-dispatch-guard.sh's written contract is 'fail OPEN. A guardian problem must NEVER wedge dispatch', and the hooks doc counts any exit other than 0 or 2, or a script that fails to start, as a blocking failure. It also closes Option G on a premise the 2026-09-10 research had already weighed: that research knew SendMessage over Remote Control and rejected it because 'container sessions and host sessions on the same box cannot see each other', which the docs still say today."
- **What changed:** all three Replace rows moved (T1-11 and T1-51 to extend, T2-12 to keep); T1-18 dropped the `onFailure` action; T2-05 and T2-10 became keep; T1-22 moved to extend and joined the canary list; T1-17 became keep, with the GA inbox socket taking its trial under T1-25. The canary became an upgrade gate with live probes, and the scheduler limit was restated (launchd does not fire while the Mac sleeps either; the real gap is that native schedulers run model prompts).

One re-review then checked the revision against the same evidence, and its verdict was uphold.

- **Verdict:** uphold. Every count reconciles; residual wording errors were fixed in place.
- **Strongest remaining objection (verbatim, one name redacted for this public repository):** "The canary is described as an upgrade gate that runs 'before switching', but nothing in the text names where that switch happens. On this machine, the launchd agent [a dotfiles job, name redacted] points the launcher at the newest binary in `versions/` as soon as that folder changes. Its own comment also says 'the updater flips ~/.claude/settings.json's autoUpdate back to true on its own.' So 'borg decides when a new CLI moves in' is a claim the text never shows how to make true."
- **Answered:** the "Gate CLI upgrades" action now puts the canary in front of that job.

## Track findings

- **T1, Claude Code CLI inventory** ([t1](tracks/t1-claude-code-inventory.md)): 64 rows, cited to `code.claude.com/docs` and the changelog. Notable since 2026-07: cross-session messaging (2.1.224), mods (2.1.287), Code Mode (2.1.323, experimental), `claude plugin eval` (2.1.269), Agent `effort` (2.1.292), 34 hook events. Corrections to the seed list: TaskOutput was removed in 2.1.277; `isolation: remote` is undocumented; routines were renamed cloud scheduled tasks in 2.1.332; `session-report` and the automation recommender are marketplace plugins, not bundled skills.
- **T2, platform inventory** ([t2](tracks/t2-platform-inventory.md)): 40 rows. Claude Ship, announced 2026-11-23 for Team and Enterprise, bundles three hosted PR agents (Code Review, GA and older than the bundle; PR Steward and Claude Approvals, beta), billed to usage credits; the local `/ship` and `/steward` need v2.1.330 and use plan usage. Billed separately: Ship agents, ultrareview after 3 free runs, Claude Tag channels, all API products.
- **T3, extensibility and limits** ([t3](tracks/t3-extensibility-limits.md)): five limits that keep bespoke code alive. Native schedulers run model prompts, not local shell jobs with no session open; messaging stops at the container boundary; worktree isolation is single-repo and git-only; no usage export for an individual subscriber; workflows and memory do not survive or reach spawned sessions, and Cortex's contract is narrower. Also: Cortex now reads `.claude/skills`, `.claude/agents` and hooks from `.claude/settings*.json`, blocking on only two events.
- **T4, precedent** ([t4](tracks/t4-precedent.md)): 24 tool responses (3 deprecated, 8 rebuilt on native, 9 kept, 4 pivoted). Tools that kept their own code were the multi-harness ones. Two tools retired their own parts for native features that were then pulled (Agent OS and the todo tools, 2.1.233; oh-my-claudecode and TeamCreate, 2.1.178). Churn: about one release a day, 64 Removed, Deprecated or Unshipped bullets, 10 Reverted, 8 Renamed.

## Methodology and limits

- Mode: decision-design. Four tracks (cap 4) ran as research-analyst agents; a scout catalogued borg; the main session ran four read-only greps and one `--help` check on 2026-12-03.
- Not an evidence-mode run: the source citations sit in the track files and were not put through the evidence citation gate. The blind reviewer spot-checks a sample.
- Track agents fetched some pages only through a summarizing fetch tool; T2 marks those quotes. Status labels marked "unstated" in T2 were left as found.
- Plan tier is assumed individual. Rows that would flip are named above the Replace list.
- Tests are proposed probes except where a row cites the overlap grep, churn grep, guard check or flag check, which ran.

## Prior work

Catalogued in [tracks/d1-prior-work-catalog.md](tracks/d1-prior-work-catalog.md) before option generation and quarantined from it. Prior work catalogued and quarantined; options above were generated from zero. Related earlier research reused rather than redone: `docs/research/2026-07-30-competitive-refresh`, `2026-08-31-plugin-coexistence`, `2026-09-03-harness-token-efficiency`, `2026-09-10-cross-machine-messaging`, `2026-10-30-evals-hillclimbing`.
