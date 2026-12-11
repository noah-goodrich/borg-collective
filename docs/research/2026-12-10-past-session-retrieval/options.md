Generated: 2026-12-10

# Problem and options

## Problem statement

Claude Code, working across about 17 repositories, keeps needing facts from past sessions: what was decided, which session fixed something, why an approach was dropped. Today it finds them by brute force: `rg`/`grep` plus whole-file reads, or a search subagent. The goal is to find and fetch those facts efficiently, without pulling large amounts of text into context.

Constraints: native files stay the source of truth, and any index is a disposable cache rebuilt from them. "Simple" means fewest moving parts, CLI-first, local-only. The same tooling must work from Snowflake's Cortex Code CLI, which cannot load Claude Code plugins. A Postgres + pgvector knowledge graph (cairn) was retired in 2026-08. Its cross-project semantic recall measured at the null baseline, and its voluntary agent-written capture produced one real row in five months.

The haystack, measured 2026-12-10:

- **Transcripts:** 2.03 GB of JSONL, but less than 1% is prose. About 40% of the bytes are API-request records and 24.5% are attachments. Retention was a 30-day rolling window until 2026-12-10, when `cleanupPeriodDays` was raised to 365.
- **Durable documents:** about 9 MB covering a year: 673 checkpoints, 143 plans, research reports and memory files.
- **Speed:** `rg` scans all 2 GB in 0.1–0.3 s. The cost is what lands in context: one broad `rg` returned ~42K tokens.
- **Real recall:** rare and mostly cheap. The one expensive pattern was a search subagent that made 49 calls (1.52M cumulative cache-read tokens) and came back with a partial answer.

## Options

### Option A: Shaped grep and a recall agent

- **What it is:** Keep `rg` as the only engine and fix how it is used. A corpus map in always-loaded instructions lists every root, including the hidden `.borg` directories that a plain `rg` skips. A small recall agent on Haiku runs a fixed protocol and returns a short, cited answer.
- **How it works:** The main session hands the question to the recall agent. The agent counts first (`rg -c`, `rg -l`), caps line width (`-M`, `-o` windows), searches markdown before transcripts, stops at 8 calls, and returns about 1.5K tokens with file and session pointers.
- **Pros:** No new state and nothing to keep in sync. Works today. Agent definitions already exist in borg.
- **Cons:** No ranking, so the agent loops. In the probe it needed twice the calls and found the right source half as often. Misses paraphrases. Raw JSONL noise still reaches the agent. Does nothing about history that ages out.
- **Key tradeoffs:** Gives up ranking and transcript-scale recall in exchange for zero infrastructure.
- **Feasibility:** High. The probe's RG arm ran exactly this protocol.
- **Estimate:** Half a session.
- **Visual:**

```mermaid
flowchart LR
  M[Main session] -->|question| R[Haiku recall agent]
  R -->|rg -c / -l / -o| F[(Files)]
  R -->|1.5K cited answer| M
```

- **Minimum viable version:** The smallest version that delivers the core value is a corpus-map line plus an `rg` flag recipe in always-loaded instructions.

### Option B: Disposable FTS5 index behind one command

- **What it is:** One SQLite FTS5 file in the cache directory, built only from the files: documents split at their headings, plus the prose of each transcript (human prompts, assistant text, tool-call commands). A `borg recall` command returns the top hits as short snippets with a date, a kind and a pointer. `borg recall show <pointer>` prints a bounded span of the source.
- **How it works:** On each query the command compares file modification times against a manifest. If anything changed it rebuilds, which took 0.6 s for documents and 5 s for all transcripts in the probe. It then runs a BM25-ranked query with optional repository, date and kind filters and prints at most about 2 KB. It needs only stock `sqlite3` and the Python standard library, so Cortex can call it too. One always-loaded line names the command. A PostToolUse hook nudges when the agent greps past-session paths by hand.
- **Pros:** Ranked results with real pointers. Half the calls and nearly twice the right pointers in the probe. Answers in milliseconds. Date filters handle "what did we decide in October". Disposable: delete the file and nothing is lost. No daemon.
- **Cons:** Transcripts can still be deleted at the source. BM25 misses some paraphrases. The JSONL format is internal to Claude Code and changes, so the extractor needs a canary. The index copies any secrets that transcripts contain. The agent may not think to call it.
- **Key tradeoffs:** Accepts a second copy of transcript prose (in a cache) and an extractor to maintain, in exchange for ranking and bounded output.
- **Feasibility:** High. The probe built and queried this design on this machine.
- **Estimate:** One to two sessions, including tests.
- **Visual:**

```mermaid
flowchart LR
  F[(Files: docs + JSONL)] -->|extract on stale| I[(recall.db cache)]
  M[Main session] -->|borg recall q| I
  I -->|top 5: date, ptr, snippet| M
  M -->|borg recall show ptr| F
```

- **Minimum viable version:** The smallest version that delivers the core value is `borg recall <terms>` over the documents only, rebuilt on every call (0.6 s), printing the top 5 snippets.

### Option C: Session ledger files

- **What it is:** A lazy sweep turns each finished transcript into a small markdown ledger file, mechanically and without an LLM. Frontmatter holds the date, repository, session id, branch, PR numbers, files edited, commands and error strings; the body holds the human prompts and the assistant's text. Ledgers live in a borg-owned state directory and become the durable record of what happened. Plain `rg` over them is cheap because the noise is gone.
- **How it works:** At SessionStart, a detached job finds any transcript without a ledger and writes one; PreCompact does the same for the current session. Ledgers are about 1–3% of transcript size. Any index (Option B's included) can be built over the ledgers instead of the raw JSONL.
- **Separation move:** Space. The raw tier stays where Claude Code owns and deletes it; the distilled tier lives in borg-owned files that survive; the index stays disposable over those files.
- **Pros:** History survives transcript deletion and format changes. Grep-friendly with no index. Exact strings (paths, PRs, errors) are kept, which LLM summaries tend to drop. Capture is derived from an artifact Claude already writes, never volunteered.
- **Cons:** A new state directory that grows by roughly 20–60 MB a month. Another copy of any secrets. A bug in the extractor persists into durable files. Still lexical.
- **Key tradeoffs:** Adds durable derived state, which the index-only options avoid, in exchange for history that outlives the vendor's retention.
- **Feasibility:** High. The extractor is the same one Option B needs.
- **Estimate:** One session.
- **Visual:**

```mermaid
flowchart LR
  T[(~/.claude JSONL)] -->|lazy sweep| L[(ledger/*.md)]
  L --> G[rg or FTS5 cache]
  T -. deleted after N days .-> X[gone]
```

- **Minimum viable version:** The smallest version that delivers the core value is one command that writes a prose-only markdown file per transcript, run in the background at SessionStart.

### Option D: Adopt hybrid semantic tools

- **What it is:** Buy, don't build. Install qmd (BM25 plus vectors plus a local reranker over markdown, with a CLI and an MCP server) for the documents, and cass (a Rust tool with BM25 and optional small embeddings, which indexes Claude Code, Codex and Cursor sessions) for the transcripts.
- **How it works:** Each tool keeps its own index and its own copy of the data, refreshed by its own update command. The agent calls their CLIs or MCP tools and gets ranked, token-budgeted hits.
- **Pros:** Catches paraphrases that BM25 misses (about +9 points recall in some benchmark setups, zero in others). No code to write. Maintained by others. cass also covers other agents.
- **Cons:** Two new runtimes (Node or Bun, plus Rust binaries), about 2 GB of local models, and Homebrew SQLite on macOS. Each tool keeps its own data copy with its own lifecycle. About 1 s of startup per cass call. Semantic recall is the capability cairn measured at the null baseline.
- **Key tradeoffs:** Trades simplicity and files-as-truth for paraphrase recall.
- **Feasibility:** Medium. The macOS SQLite extension path and model downloads are known friction.
- **Estimate:** One session to install and wire up, then ongoing upkeep across two outside projects.
- **Visual:**

```mermaid
flowchart LR
  D[(docs)] --> Q[qmd: BM25+vec+rerank]
  J[(JSONL)] --> C[cass: BM25+MiniLM]
  M[Main session] --> Q
  M --> C
```

- **Minimum viable version:** The smallest version that delivers the core value is qmd over the documents in BM25-only mode, with no models.

### Option E: Triggered recall

- **What it is:** Option B's index, plus a hook that runs the search on the user's behalf whenever a prompt looks like a question about the past ("last time", "we decided", "which session", "why did we"). The hook injects the top 5 pointers, about 330 tokens, and injects nothing otherwise.
- **How it works:** A UserPromptSubmit hook matches recall-shaped phrasing, runs `borg recall` on the prompt, and adds the hits as context. A PostToolUse hook also nudges when the agent greps past-session paths by hand.
- **Separation move:** Condition. Recall is passively present when the conversation turns to the past, and costs nothing when it does not.
- **Pros:** Removes the "agent forgot to call the tool" failure (one vendor eval saw an on-demand skill skipped in 56% of cases). Cost is bounded and conditional. Deterministic.
- **Cons:** Keyword triggers misfire both ways: false positives inject noise, and the agent's own mid-task recall needs are invisible to a prompt hook. Cortex support for UserPromptSubmit context is unverified. It resembles the auto-injection pattern whose costs other tools have documented.
- **Key tradeoffs:** Trades some injected noise for guaranteed presence.
- **Feasibility:** Medium to high once B exists.
- **Estimate:** Half a session on top of B.
- **Visual:**

```mermaid
flowchart LR
  U[User prompt] -->|recall-shaped?| H{hook}
  H -->|yes| I[(recall.db)]
  I -->|top 5 pointers| C[Context]
  H -->|no| N[nothing]
```

- **Minimum viable version:** The smallest version that delivers the core value is the UserPromptSubmit hook with five trigger phrases, injecting at most 400 tokens.

## Chosen option (revised after two blind reviews)

The first review returned "revise". The re-review also returned "revise", at patch level; its five patches (whole-file re-extraction, in-place SQLite updates, an archive that never drops an inode, a coverage canary, and purge) are folded in below. It found no fatal flaw, but it required durability now, incremental indexing, a correct grep fallback, usage logging and an invocation eval. The revised choice is **Option B with a raw archive (B′)**:

1. **Archive, no extractor.** A sweep at SessionStart (detached), PreCompact and SessionEnd hard-links every `~/.claude/projects/**/*.jsonl`, plus the `*.jsonl.superseded-*` files, into a borg-owned folder on the same APFS volume, outside any `projects/` directory. It never drops an archived inode: a changed inode gets a new name keyed by session and inode. Links go through a temp name plus rename so parallel sweeps cannot race, and a cross-volume EXDEV fails loudly. A hard link costs no disk until Claude Code deletes the original. The canary watches archive coverage (live transcripts older than the last sweep with link count 1, and the last sweep's age) and surfaces in the borg briefing. This replaces Option C's derived ledgers.
2. **Index.** `borg recall` is an SQLite FTS5 cache over the archive plus the documents: every repository's checkpoints, plans, research, `learned.md`, memory files and handovers.
   - When a file's path, inode, size or mtime changes, delete its rows and re-extract it whole in one transaction with a busy timeout, skipping a trailing line with no newline;
   - dedupe messages by uuid;
   - temp build plus rename only for the full rebuild after an extractor-version change, under a lock (never rename over an open database);
   - tool-call rows down-weighted, and the calling session (`CLAUDE_CODE_SESSION_ID`) and its subagent files excluded.
3. **Output.** At most 5 hits, each with a date, kind, repository, pointer and a snippet of 300 characters or fewer, about 2 KB in all. Every result ends by telling the agent to run `borg recall show <pointer>` before quoting. `show` prints a bounded span.
4. **Presence.** One always-loaded line names `borg recall`, followed by Option A's corpus map and `rg` recipe, which lists the hidden `.borg` roots, as the fallback. Cortex's always-loaded rules carry the same lines. A PostToolUse hook nudges when Bash or Grep scans past-session paths by hand.
5. **Measurement.** Every `borg recall` call and every nudge is logged, following the existing `memory-hits.log` pattern. Written triggers:
   - after 4 weeks, adopt Option E if organic calls are near zero or nudges outnumber calls;
   - retire the index if it goes unused for 8 weeks.

   Before it is called done, a small invocation eval runs in Claude Code and in Cortex: recall-shaped tasks with only the always-loaded line, checking whether the model calls `borg recall`.
6. **Build order.** Archive sweep and transcript index first, documents last, and only if the usage log shows demand.
7. **Purge and privacy.** `borg recall purge` (by session, project or all) removes archive links and index rows. The docs state that `claude purge` and session Delete no longer remove the data. A written archive retention policy is due before the 365-day sweep starts deleting originals (about December 2027, then about 2 GB a month).
8. **Claims.** The record claims efficiency and pointer accuracy, not correctness (6 vs 5 at n=10). It names the existing tools passed over (omnirecall, agsearch, search-claude-history, cass, episodic-memory, claude-mem, qmd). None of them indexes borg's markdown corpus, and most keep their own data copy or need a new runtime.

Option C is superseded by the archive. Option E stays deferred behind the written trigger in item 5. Option D is not adopted.
