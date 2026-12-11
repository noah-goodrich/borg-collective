# Directive: Session spend, a cold-return guard and a weekly report

*Filed: 2026-12-11 · Status: Accepted 2026-12-11 · Owner: Noah · Parent: none*

**tl;dr** — About a fifth of main-session list-price spend is the write premium on returning to a session that sat idle past the 1-hour cache, and nothing measures it or stops it. Hold the first prompt on a cold, large session (exit 2) with `/clear` as the cheap path, and report the effect weekly from transcripts with a pre-registered keep-or-kill number.

> **Decided by Noah 2026-12-11:** (1) hold the first prompt on a cold session, with `/clear` as the cheap path; a held prompt never reaches the model, so it costs nothing, and sending it again continues at full price. (2) Earlier compaction (a 200K auto-compact window) is deferred to its own two-week experiment after the guard's effect is measured, so the two savings are not confounded.

Related, not a dependency: `2026-12-10-past-session-recall.md` (PR #650) is a separate goal. This directive is secondary to it.

## Problem

Measured 2026-12-11 from Claude Code transcripts modified on or after 2026-11-12 (mostly the last 4 weeks): 173 main sessions with calls, 1,279 subagent transcripts, 40,005 API calls after dedupe by `message.id`. Claude Code writes one transcript line per content block with the same id, so without dedupe every figure inflates about 2.2x. An independent recompute matched within 2 points. Figures are shares and per-event prices at list price (platform.claude.com pricing, read 2026-12-11), not the bill: a subscription is billed by plan.

- **Tokens and dollars disagree.** Cache reads are 95.4% of tokens but 34.3% of dollars. Cache writes are 4.0% of tokens and 44.0% of dollars. Output, thinking included, is 0.6% and 21.7%. "90% of tokens is the conversation re-reading itself" holds for tokens, not dollars.
- **Main sessions are 58% of dollars, subagents 42%.**
- **Cold returns are the largest single lever.** Main sessions use the 1-hour cache. 204 main calls came after an idle gap over 1 hour, and 199 rewrote the whole context. Their write premium (write price minus a read) is 20.6% of main-session dollars. At the median prior context of 186K tokens that is about $1.49 per return on Opus 5.5, against $0.04 for a warm read.
- **A link-up does not avoid it.** A link-up in a cold session is itself a model turn, and it rewrites the context first. `/clear` avoids it: the next prompt writes only the startup context (median 44K) plus the restored checkpoint, about 50K tokens and roughly $0.40.
- **Estimated saving** (an estimate): about 73% of the premium, roughly 15% of main-session spend.
- **Spend is concentrated and late.** 48.9% of main dollars sit on calls carrying more than 200K tokens, 90.3% on calls over 100K. The top 10% of main sessions by cost hold 68% of main dollars. Auto-compaction fires at a median 268K (83 compactions in 29 of 174 main transcripts, a median 73 calls apart).
- **No measurement exists.** These numbers took an ad-hoc script. Nothing re-runs it, so no change to spend can be shown to have worked.

## Solution

Two parts and a decision rule. Nothing is built by this directive; it files the design.

### 1. `borg spend`: a weekly report

A command in `borg_core` (pure core, thin `borg.zsh` wrapper, tests in the same commit). It reads Claude Code transcripts, dedupes by `message.id`, and prints, for main sessions and subagents separately: the token and dollar split by cache read, cache write and output; the cold-return premium share of main dollars; the share of calls over 200K tokens; the top-10% session share. It also reads the guard's JSONL log (part 2) for holds, passes and what followed each hold. Today's numbers above are the baseline.

- **Prices live in one table** in one module, each row carrying its source URL and read date. A model with no row prints `unpriced`, never a guess.
- **Delivery: a weekly launchd job in the `bin/borg-memory-gate` pattern**, not a `borg link --brief` line. The keep-or-kill verdict needs a channel that interrupts on a state transition (macOS notification, plus a verdict file the SessionStart hook surfaces), the lesson of `2026-08-08-cairn-decommission-and-unconditional-block.md` Phase 1.6: printing to a log is not delivery. A brief line is read only when someone looks, which is the failure the guard exists to avoid. `borg spend` also runs by hand. Read `docs/agents/launchd.md` before adding the agent.

### 2. The cold-return guard

A `UserPromptSubmit` hook for main sessions, registered in `HOOKS_JSON` in `scripts/build-plugin.sh` and in the Cortex arrays in `borg.zsh` only if Cortex support is verified (see Risks). Python 3, stdlib only, because it needs a JSON parse plus transcript string work (`hooks/CLAUDE.md`, subprocess-count rule).

- **Reads the transcript tail**, from the payload's `transcript_path`: the last API call's timestamp and its context size (input plus cache read plus cache write tokens).
- **Holds** (exit 2) when idle is over 60 minutes and context is over 120K tokens. The stderr message gives the idle time, the context size, the estimated rewrite cost at the session model's price from the price table, the latest checkpoint's age, and the cheap path: `/clear` restores the checkpoint, then `/borg-link`.
- **A resend within 10 minutes passes**, via a state file keyed by session id. A held prompt costs nothing; the resend continues at full price.
- **`BORG_COLD_GUARD=0` disables it.** Subagents are not guarded.
- **Logs every hold and pass** to a JSONL file in the state root (rotated per `hooks/CLAUDE.md` log retention) that `borg spend` reads.
- **Fails open on any error**: missing transcript, parse failure, unknown model, no `python3`. The exit code is 0.

`hooks/borg-link-down.sh` already restores the checkpoint after `/clear`. It is registered with matcher `""` (`scripts/build-plugin.sh`, SessionStart) and reads no `source` field, so it runs on `source=clear`, and it injects the newest checkpoint in the directory (`hooks/borg-link-down.sh`, the "Latest checkpoint for THIS DIRECTORY" block). No new restore code is needed, only a test that pins it (AC5).

### 3. Keep or kill

Proposed numbers, pre-registered here before the guard ships. After 4 weeks live, `borg spend` reports both:

- the cold-return premium share of main dollars falls from 20.6% to under 8%, and
- at least half of holds are followed by `/clear` (the next session event for that pane).

Both met: keep. Otherwise revise the thresholds or the message, or retire the hook. The verdict comes from `borg spend`, not from memory.

### 4. Open item

`/clear` loses whatever happened since the last checkpoint. That work stays on disk: the R1 archive keeps it and R2 `borg recall` finds it (the past-session-recall directive). A later step may write a checkpoint while the cache is still warm. Not in this directive.

## Acceptance criteria

Tiers per `docs/agents/testing-tiers.md`. All are Tier 1 unless stated. The guard's fixtures are transcript lines; idle time and context size are derived by the code from those lines. No test injects either number (testing-tiers rule 5).

1. **Report, split and dedupe.** `borg spend` over a fixture transcript directory prints the cache read, write and output split for main sessions and subagents separately, counting a message once when its id appears on several lines. Verify: pytest on a fixture with one id repeated across three lines; the asserted totals count it once.
2. **Report, the four measures.** It prints the cold-return premium share, the share of calls over 200K and the top-10% session share. Verify: pytest on a fixture with a known cold gap, a warm gap and a short rebuild; the premium counts only the cold gap with a full rewrite.
3. **One price table.** Every price comes from one module, each row with source and date; an unknown model prints `unpriced`. Verify: pytest asserts every row has a source and a date, and a grep test fails when a price literal appears elsewhere in `borg_core/`.
4. **Guard holds on a cold, large session.** From a transcript fixture whose last call is 61+ minutes before the prompt and whose last usage lines sum to over 120K, the hook exits 2 and stderr names idle time, context size, estimated cost, checkpoint age and `/clear`. Verify: bats runs the hook against that fixture with the clock set only through the payload's and transcript's own timestamps.
5. **Guard stays quiet when it should (negatives).** Exit 0 for idle 59 minutes, for context under 120K, with `BORG_COLD_GUARD=0`, and in a subagent. Verify: one bats case each, each derived from fixture transcripts. Plus a link-down pin: `hooks/borg-link-down.sh` with `source` set to `clear` still injects the newest checkpoint. Verify: bats on a temp repository with a checkpoint.
6. **Resend passes.** A second identical prompt within 10 minutes exits 0; after 10 minutes it holds again. Verify: bats on the state file keyed by session id.
7. **Fails open.** A missing or garbled `transcript_path`, an empty tail, an unpriced model and an unwritable state directory each exit 0. Verify: bats cases, one per fault; mutation-check by making the hook exit 1 on a parse error and see them go red.
8. **Log feeds the report.** Each hold and pass appends one JSONL row, and `borg spend` reads those rows to print holds, passes and the share of holds followed by `/clear`. Verify: pytest round-trips a log fixture. Rotation follows `_borg_rotate_log`.
9. **Registered, and parity holds.** The hook sits in `HOOKS_JSON` and in one of the `_BORG_CORTEX_*` arrays or the "stays out on purpose" list with a reason. Verify: `tests/cortex_parity.bats`.
10. **Delivery is unattended.** The weekly agent writes a verdict file and notifies on a transition, and a PASS clears a prior FAIL. Verify: bats against the job in the `bin/borg-memory-gate` test pattern.
11. **Baseline recorded.** The first `borg spend` run on this machine is committed to the PR description with the 20.6% figure beside it. Verify: reviewer reads it (the one non-scripted check).

## Risks

- **Hook mechanics are cited, not re-verified.** The repo already relies on `session_id` and `transcript_path` in hook payloads (`hooks/borg-link-down.sh`, `hooks/CLAUDE.md`). That `UserPromptSubmit` receives both and that exit 2 blocks the prompt and shows stderr to the user was not confirmed against the Claude Code hooks docs while writing this. Confirm before building. `UserPromptSubmit` in Cortex is unverified; Cortex's own restore hook uses it for context, which does not show that exit 2 blocks.
- **The 60-minute idle line assumes the 1-hour cache.** If the cache TTL changes, the threshold is wrong. Keep it one constant, tied to the price-table date.
- **The saving is an estimate.** The 73% and the 15% assume the post-`/clear` prompt writes about 50K. The keep-or-kill number is measured, not estimated.

## Non-Goals

- Not earlier compaction. A 200K auto-compact window is deferred to its own two-week experiment after the guard's effect is measured (Decision 2).
- Not a total-dollar dashboard. The report shows shares and per-event prices.
- Not a billing tool. Prices are list prices; a subscription is billed by plan.
- Not subagent cache policy, and not short-gap rebuilds (5 minutes or less, 63 calls, 5.0% of main dollars, likely compaction rebuilds and model switches).
- Not writing a checkpoint at hold time (item 4).
- Not the past-session-recall work (PR #650).

## Alternatives Considered

- **A "cold" marker only, no hold.** Depends on the user noticing it, which is unmeasured. Rejected for the cairn reason that killed nudges (`2026-08-08-cairn-decommission-and-unconditional-block.md`). The hold is the only form that cannot be ignored.
- **Keep-alive pings to hold the cache warm.** Adds turns and context clutter, and wastes money across overnight idles. Rejected.
- **Auto `/clear` of idle tmux panes.** Would orphan a pane waiting on a background agent or workflow, and no tested detection exists. Rejected.
- **A 200K compaction window.** About 5% of main spend (estimate: the average context in compacting sessions drops by about a fifth, and those sessions hold 76% of main dollars), offset by more lossy compactions at roughly $0.35 each on Opus. Deferred, not rejected (Decision 2).
- **A 1-hour TTL for subagents.** Subagent misses at the 5-minute TTL are 7.6% of subagent dollars, but a 1-hour TTL raises every write from 1.25x to 2x, and writes are 43% of subagent dollars. A net loss.
- **Trim carried tool output.** 5.5% of main spend on a weighted basis (Bash 2.4%, Read 1.4%). Small, and `large-output-nudge.sh` already covers it.
- **Trim the always-loaded startup context.** The median 44K is roughly 10% of main spend at real prices (estimate). Real, but each piece has a reason to be loaded; a separate directive if wanted.
- **Link-up in the cold session instead of `/clear`.** A link-up is a model turn that rewrites the context first, so it pays the premium it was meant to avoid.
