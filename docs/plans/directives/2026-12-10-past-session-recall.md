# Directive: Past-session recall (`borg recall`)

*Filed: 2026-12-10 · Status: Proposed*

**tl;dr** — Claude Code was deleting session transcripts after 30 days, and the agent finds facts in what is left by grepping 2 GB, where one broad search returned about 42K tokens. Keep every transcript as a hard link that borg owns, then put one `borg recall` command over a disposable SQLite FTS5 catalog, so a lookup returns five cited snippets in about 2 KB.

> **Filing and the R1 build approved by Noah 2026-12-10.** R2 and R3 await acceptance. Research, options, probe and both blind reviews: `docs/research/2026-12-10-past-session-retrieval/recommendation.md`.

## Problem

- **Transcripts were being deleted.** `cleanupPeriodDays` was unset, so the documented default of 30 days applied; on 2026-12-10 only 58 of 1,644 transcript files were older than 31 days. It was raised to 365 the same day, but anthropics/claude-code#41458 reports deletions with retention set high, and the deletion is silent and permanent.
- **The cost is what lands in context.** `rg` sweeps all 2.03 GB in 0.1 to 0.3 s. One broad query returned about 42K tokens, where a ranked top five is about 330. The worst hunt on record was a scout that made 49 calls, read 1.52M cumulative cache tokens and came back with a partial answer.
- **Under 1% of transcript tokens are conversation:** 4.3M of 507M. API-request records are 40% of the bytes and attachments 24.5%.
- **Ranked search won the probe on cost and pointers.** On 10 reworded questions with Haiku searchers and a blind grader, FTS5 used 29 tool calls against 60 for shaped `rg`, named the right source 9 times against 5, and used 39% fewer input tokens. Correctness tied within noise, 6 against 5.
- **A plain `rg` misses every checkpoint**, because `.borg/` is a hidden directory and `rg` skips those by default.

## Solution

Three PRs in order, each shippable alone. Logic lives in `borg_core/recall/` with tests; shell and hooks are wrappers.

- **R1 — Archive sweep.** Hard-link every `~/.claude/projects/**/*.jsonl` and `*.jsonl.superseded-*` into `transcripts/` under borg's state root. That is the same APFS volume, outside any `projects/` directory.
  - Triggers: SessionStart (detached), PreCompact and SessionEnd.
  - Never drop an archived inode. A changed inode gets a new name keyed by session and inode.
  - Link through a temp name plus rename, so parallel sweeps cannot race. EXDEV (cross-volume) fails loudly.
  - Coverage canary: live transcripts older than the last sweep that still have link count 1, plus the last sweep's age, shown in the borg briefing.
  - `borg recall purge` by session, by project or all. `BORG_TRANSCRIPT_ARCHIVE=0` opts out.
- **R2 — Transcript catalog.** `borg recall <terms>` queries an FTS5 file in the cache directory, built from the archive.
  - Extract only human prompts, assistant text and tool-call commands, deduped by uuid.
  - When a file's path, inode, size or mtime changes, delete its rows and re-extract it in one transaction with a busy timeout. Skip a trailing line with no newline.
  - A temp build plus rename happens only for a full rebuild after an extractor-version change, under a lock.
  - Down-weight tool-call rows. Exclude the calling session (`CLAUDE_CODE_SESSION_ID`) and its subagent files.
  - Output: at most 5 hits in about 2 KB, each with a date, kind, repository, pointer and a snippet of 300 characters or fewer. It ends with `borg recall show <pointer>`, which prints a bounded span.
  - One always-loaded line in `borg-managed.md` and in Cortex's rules names the command, followed by a corpus map and an `rg` recipe that includes the hidden `.borg` roots.
  - A PreToolUse hook denies main-session Bash, Grep, Glob and Read on past-session transcripts and the archive, and the deny message carries the exact `borg recall` command. Every call and every deny is logged. Revised 2026-12-11; the catalog directive has the design.
- **R3 — Documents, gated.** Add checkpoints, plans, research, `learned.md`, memory files and handovers to the catalog only if R2's usage log shows organic calls after 4 weeks. On the probe's markdown-only questions, `rg` did as well.

## Acceptance criteria

R1:

- [ ] A test sweeps a temp HOME. Every `.jsonl` and `.superseded-*` file gets an archive name, a second sweep changes nothing, and an inode swap adds a second name while keeping the first. Verify: the test's name in the PR.
- [ ] Deleting a source file leaves its archive copy readable. Verify: test.
- [ ] A cross-volume target exits non-zero with a message naming EXDEV. Verify: test.
- [ ] The briefing shows a coverage warning when a live transcript older than the last sweep has link count 1, or when the last sweep is over 24 hours old. Verify: test, then a live `borg link` screenshot or paste in the PR.
- [ ] `borg recall purge --session <id>` removes that session's archive names. Verify: test.
- [ ] The hooks ship through the plugin build, and the SessionStart path returns inside its budget because the sweep runs detached. Verify: `build-plugin.sh` diff plus a timed run.
- [ ] Live check on Noah's machine after one session: a live transcript reads link count 2, and the archive holds at least as many transcripts as `~/.claude/projects`.

R2:

- [ ] The probe's 10 questions (kept outside the repo under the state root's `recall-eval/`) re-run through `borg recall` with at most 29 tool calls and at least 9 right sources. Verify: results in the PR.
- [ ] Output never exceeds 5 hits or 2 KB, and every hit carries a pointer that `show` resolves. Verify: test.
- [ ] A trailing partial line is skipped, then indexed on the next call once complete. Verify: test.
- [ ] The calling session and its subagents never appear in results. Verify: test.
- [ ] Invocation eval: recall-shaped tasks in Claude Code and in Cortex, with only the always-loaded line, record how often the model calls `borg recall`. Verify: rates recorded in the PR. They are a baseline, not a gate.

## Non-Goals

- No embeddings or semantic search. cairn measured cross-project semantic recall at the null baseline, and stemmed FTS5 named the right source for 9 of 10 reworded questions.
- No LLM summaries or digests of sessions.
- No daemon and no MCP server. Cortex reaches a plain command.
- No prompt-triggered injection (Option E). Rejected as an adoption fix on 2026-12-11: cairn's injection fired 98.9% of the time with no value. The deny hook replaces it.
- No indexing of Cortex's own sessions.
- No fix for anthropics/claude-code#41458. The archive routes around it.

## Alternatives Considered

- **Shaped grep plus a Haiku recall agent.** Kept as the fallback recipe only. Alone it took 60 calls to FTS5's 29 and found the right source 5 times in 10.
- **Derived ledger files per session.** Superseded. A hard link keeps the native file at no disk cost until the original is deleted, while ledgers add an extractor whose bugs persist in durable files.
- **Adopt qmd and cass.** Rejected. That means two new runtimes, about 2 GB of models, Homebrew SQLite and two private data copies, and neither tool indexes borg's markdown.
- **The 365-day setting alone.** Rejected. #41458 deletes with retention set high, and a setting leaves nothing to audit after a loss.
- **omnirecall, agsearch, search-claude-history, episodic-memory, claude-mem.** Rejected. None indexes borg's markdown. claude-mem runs a daemon and an LLM observer and measured about 5,200 extra tokens per request in one test.

## Risks

- **The archive outlives `claude purge`.** Transcripts can hold plaintext credentials. R1 ships `borg recall purge`, and the always-loaded line says that Claude Code's own delete no longer removes the data.
- **Disk from December 2027.** Once 365-day deletions start, the archive holds about 2 GB a month. A written retention policy is due before then.
- **The JSONL format is internal to Claude Code.** R2's extractor pins a version and rebuilds on change. A schema drift that drops rows to zero has to show in the coverage canary, not pass silently.
