# Directive: Usage-panel fixes: one PR thread per session, enforced
*Parent plan: 2026-10-30-evals-and-description-hillclimb*
*Filed: 2026-12-03*

- Plan-slug: `2026-12-03-usage-panel-fixes`
- Status: locked 2026-12-03

tl;dr: Claude Code's /usage panel (2026-12-03, last 24h, this machine, shares overlap) listed: 71% of sessions active over many hours (requests in 8+ separate hours); 47% start fresh when you switch tasks (/clear); 39% save workflows for big tasks (150 agents ran); 27% review the borg-collective plugin; 20% check which model borg-nanoprobe subagents use. Two causes cover most of it: one session carrying many PR threads for many hours, and the agent volume that session spawns. This directive makes "one PR thread per session" enforced, fixes the meter, caps redundant agent runs, measures plugin context, and resets the default main model to Opus.

## Problem

Measured 2026-12-03 with the fixed meter from PR #582, for a drone session in another repository (session 58aadde6), window 2026-12-02T13:42Z to 2026-12-03T03:30Z. Prices are the token-cost skill's stand-ins (it has no 5.5 rows): Fable $10/$50 per M in/out with $1.00 cache read; Opus $5/$25 with $0.50; Sonnet $3/$15 with $0.30.

| Measure                    | Value                       |
|----------------------------|-----------------------------|
| Total cost                 | $275.06                     |
| Main loop                  | $141.97 (249 requests)      |
| Agents                     | $133.09 (48%, 2483 req)     |
| PRs opened                 | 10                          |
| Cost per PR                | $27.51 (lean waves: $4.18)  |
| Active hours               | 10                          |
| Main cache reads           | $94.62 (67% of main)        |
| Cold rewrites after idle   | 2 wakes, 991k tok, $19.83   |
| Agent transcripts          | 145                         |
| Workflow-subagent          | 65                          |
| borg-nanoprobe             | 40                          |
| borg-verifier              | 31 (about 3 per PR)         |

- All 249 main requests ran on claude-fable-5-2. All 145 agent transcripts sit under `subagents/workflows/wf_*/`.
- Before #582, `borg spend --session` reported agents $0.00 for this session because it did not read workflow-nested transcripts. Every agent figure measured before #582 is low.
- Model default: `drone.zsh:493` and `borg.zsh:1997` launch with `--model ${BORG_CLAUDE_MODEL:-opus} --effort ${BORG_CLAUDE_EFFORT:-xhigh}`. But `~/.claude/settings.json` had `"model": "fable"`, left by a /model change, and `config/claude/settings.base.json` does not manage the key. The session ran on Fable, so it was started or switched outside that flag.
- Nanoprobe model: `agents/borg-nanoprobe.md` and the installed 0.9.14 copy pin claude-sonnet-5-5 at effort medium, and every recent run in `borg nanoprobes` matches. No change. Nanoprobe cost is turns and context, which lean-agent-waves AC2 and AC3 target.
- Nothing stops a session from carrying many PR threads over many hours. The only guard is habit.

## Solution

1. **Fix the meter (AC1).** `borg spend` reads agent transcripts at any depth under `subagents/` and reports active hours, so the other levers can be proven.
2. **Session-hygiene block (AC2).** A UserPromptSubmit hook refuses a prompt when the session is stale (idle over 60 minutes with context over 100k tokens) or long (8 or more active hours). The message gives the cost of waking it and the way out: `/borg-link-up`, then `/clear`.
3. **Agent volume rules (AC3).** /borg-verify skips a PR that already has a PASS at the same head SHA. The Queen text says a single PR thread never uses Workflow.
4. **Measure plugin context (AC4).** Record what the plugin adds to a session, then cut the largest piece or say why it stays. The skill and agent listing is measured with Claude Code's built-in /skill-doctor; SessionStart output and hook context are still counted from a transcript.
5. **Outcome gate (AC5).** Read the fixed meter one week after AC2 ships.
6. **Opus by default (AC7).** The main-model default is Opus and Fable is chosen by hand. SessionStart says so when a session's model outranks the default.

## Acceptance criteria

- [ ] AC1. `borg spend` counts every agent and reports active hours. Agent transcripts at any depth under `subagents/` (direct and workflow-nested) are priced and counted. `active hours` is the count of distinct UTC hours with at least one main-transcript request, computed by a pure function. Delivered by PR #582 (open).
  - Verify: `python3 -m pytest borg_core/spend` with the nested-layout and three-hours fixtures. `borg spend --session 58aadde6-de2f-4008-af59-9ca611c067ea` shows agent requests above 0.
- [ ] AC2. Session-hygiene block. A UserPromptSubmit hook refuses the prompt when the session has been idle more than 60 minutes with context above 100k tokens, or has 8 or more active hours.
  - The message gives idle minutes, context size, the estimated cache-rewrite cost, and the next steps `/borg-link-up` then `/clear` (SessionStart restores the checkpoint).
  - A prompt invoking /borg-link-up always passes.
  - A prompt starting with `keep:` overrides the block until the next threshold crossing.
  - `BORG_SESSION_GUARD=0` disables it.
  - The decision is one pure function of idle minutes, context tokens and active hours, shared with lean-agent-waves AC3 (one core in `borg_core`, two callers).
  - Verify: unit tests over each threshold above and below, the `keep:` override and the link-up pass-through. A bats test shows a block for a stale fixture, silence for a fresh one and silence with the kill switch.
- [ ] AC3. Agent volume rules. /borg-verify skips a PR that already has a PASS verdict at the same head SHA, and the Queen orchestration text (near `borg.zsh:1966`) states that a single PR thread never uses Workflow.
  - Verify: a unit test on the skip decision; a bats contract test on the built Queen text.
- [ ] AC4. Plugin context measured, then capped. An evidence file under `docs/evidence/` records the token size of each thing the plugin adds to a session (SessionStart output, each per-tool hook additionalContext, the skill and agent listing). SessionStart output and each hook additionalContext come from one real transcript. The skill and agent listing comes from a /skill-doctor run, which shows each skill's context cost and how often it is used; the file records the Claude Code CLI version and the date of that run. The largest one is cut, or the file says why it stays.
  - Verify: `tests/context_budget.bats` caps each at its measured size or below. It stays the one automated cap; /skill-doctor is evidence, not a test.
- [ ] AC5. One-week outcome gate, read 7 days after AC2 ships, with AC1's report:
  - no main session with 8 or more active hours, except those overridden with `keep:`
  - main-loop cold rewrites after idle under 5% of main cost
  - the per-model split of main cost reported
  - Noah re-reads the /usage panel and the new shares are recorded under Decisions
  - Verify: the `borg spend` output and the recorded panel shares, under Decisions.
- [ ] AC6. Nothing breaks: `make test` (coverage at least 90%), `make test-bats`, `make lint`, and the #480 trigger suites pass on the rebuilt plugin.
  - Verify: CI green on every PR, plus the trigger suites run against the rebuilt plugin.
- [ ] AC7. Main-model default is Opus, Fable by hand. `~/.claude/settings.json` `"model"` is `"opus"` (flipped from `"fable"` by the Queen on 2026-12-03, outside the repo). SessionStart prints one line when a session's model ranks above `BORG_CLAUDE_MODEL` (default opus), so a persisted /model fable is caught. Ranking is a pure function (fable > opus > sonnet > haiku).
  - Verify: a unit test on the ranking; a bats test on the SessionStart line for a fable fixture and silence for opus.

## Testability

- **AC2, AC3 and AC7 decisions are pure functions in `borg_core`, tested with pytest:** the idle/context/hours block decision, the verify skip decision, and the model ranking. The hooks are thin wrappers that gather inputs and print the result, tested with bats. This follows CLAUDE.md "Logic goes in a testable core. Shell is a wrapper. New modules ship with tests in the same commit."
- **AC1:** the active-hours count and the nested-transcript walk are pure functions in `borg_core/spend/`, tested with fixtures. The CLI is a thin shell around them.
- **Hook cost:** the AC2 hook runs on every prompt, so it must not reparse a large transcript each time. It keeps a per-session state file, or reads only the transcript tail.
- **Model source:** the SessionStart payload may not carry the model. If it does not, AC7 reads it from the transcript's first assistant message. Check the payload first.
- **AC4 and AC5** are evidence files, checked by reading them. AC4's cap is the one automated check (`tests/context_budget.bats`). Its skill and agent listing figures are read from a /skill-doctor run (CLI version and date recorded in the evidence file), not from a transcript; /skill-doctor needs feature-flag fetching, so run it in an interactive session.
- **Existing code with unknown coverage:** the UserPromptSubmit and SessionStart hook paths this touches. Measure their bats coverage before refactoring.

## Non-Goals

- Changing the nanoprobe model.
- lean-agent-waves AC2 to AC5. That directive keeps them.
- Code in other repositories.
- Changing drone's default effort (xhigh). Noted as a follow-up to measure.
- Rebuilding the /usage panel.

## Alternatives Considered

- **Warn instead of block.** Noah chose block on 2026-12-03.
- **Habit only, no code.** Rejected: habits decay. Precedent is the 2026-10-04 stop-hook-warnings directive.
- **Sonnet as the default main model.** Rejected: drone main loops do planning and review judgment.
- **Model measurement only.** Rejected in favor of the default change, since the cost gap is already measured.

## Ship definition

Each AC is its own PR through the required checks, merged with the head SHA pinned. AC1 (PR #582) ships now. AC2 to AC7 start after release 0.9.15 ships, the same gate lean-agent-waves is parked on. A release follows AC2, AC3, AC4 and AC7. AC5 is read 7 days after AC2 ships.

## Timeline

About 5 sessions of 2 hours, plus a 15-minute AC5 read. AC1 is already built; AC2 to AC7 wait for 0.9.15.

## Risks

- **The meter undercounted agents until #582,** so every agent figure before it is low.
- **A block that fires mid-thread interrupts work.** Mitigation: the `keep:` override, the /borg-link-up pass-through and the kill switch.
- **Two idle/context decision functions drift.** Mitigation: one core shared with lean-agent-waves AC3.
- **/clear without link-up loses session state.** Mitigation: the block message lists link-up first.
- **/model persists into settings.json,** so the default drifts again. Mitigation: AC7's SessionStart line.
- **The price table lacks 5.5 rows.** Gates are ratios, not dollars, where possible.

## The Collective Review

**Code owners summoned:** Ops Engineer (spend, hooks on every prompt), Security Auditor (state file and transcript reads). **Rotating specialist:** The Devil's Advocate, because a block can cost more in lost work than the cache rewrites it prevents.

**The Scope Hawk:** "AC1 is built. AC2 and AC7 are the levers; AC3 and AC4 are small. AC5 is a read, not work. Do not add a dashboard."

**The Craftsperson:** "One core for idle and context, two callers. The hook must not reparse a large transcript on every prompt: state file or tail read."

**The Performance Engineer:** "Cold rewrites were $19.83 of $141.97 main cost, and cache reads were 67% of main. The panel shares are a symptom; the gate is the AC5 numbers."

**The Readability Advocate:** "The block message gives idle minutes, context size, cost and two commands, in that order. Nothing to decode."

**The User Advocate:** "A block that cannot be overridden gets disabled. Keep `keep:`, the link-up pass-through and the kill switch from day one."

**The Devil's Advocate:** "The 10-hour session produced 10 PRs. If the block splits that into ten sessions, each pays a fresh-start cost. The AC5 read compares cost per PR, not only hours."

## Scope changes

- 2026-12-03: AC4's evidence for the skill and agent listing now comes from a /skill-doctor run (CLI version and date recorded), per research PR #586 (T1-11: /skill-doctor shows each skill's context cost and usage, GA since changelog 2.1.261). SessionStart and per-hook additionalContext are measured as before, and `tests/context_budget.bats` stays the one automated cap. No criterion is ticked and AC4 is not started; AC2 to AC7 stay gated on release 0.9.15.

## Decisions

- 2026-12-03 (Noah): sequencing is meter fix now, the rest after 0.9.15.
- 2026-12-03 (Noah): AC2 blocks rather than warns.
- 2026-12-03 (Noah): main-model default is Opus with Fable chosen by hand. Settings flipped the same day.
- 2026-12-03 (Noah): plan locked as revised, with seven criteria.
