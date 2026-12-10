Generated: 2026-12-10

# Finding needles in past sessions

Decision-design research. Problem statement and the full option blocks: [options.md](options.md). Local experiment: [probe.md](probe.md). Existing tools: [prior-work.md](prior-work.md). Track source records: [tracks/](tracks/).

Design review: blind review run 2026-12-10, verdict revise; after revision, one re-review, verdict revise at patch level (same option, defect fixes). The patches are applied below without a third round, because borg's own measurement found review loops do not converge (see [Blind review](#blind-review)).

AI-scoring: 95/100

## Glossary

- **transcript**: the file Claude Code writes for every session, one JSON record per line (JSONL), under `~/.claude/projects/`.
- **checkpoint**: a markdown hand-off note borg writes at the end of a session, in `<repo>/.borg/checkpoints/`.
- **rg (ripgrep)**: a very fast command-line text search. It reads files directly and keeps no index.
- **index**: a lookup file built from other files, like a library's card catalog. Delete it and the books are still on the shelf.
- **FTS5**: the full-text search engine built into SQLite. It is already on this Mac, inside `sqlite3`.
- **BM25**: the scoring formula FTS5 uses to rank hits. Rare words that appear often in a passage push it up.
- **embeddings**: numbers a model assigns to text so that passages with similar meaning sit close together. The engine behind "semantic search".
- **hard link**: a second name for the same file on disk. The data stays until every name is deleted.
- **inode**: the disk's internal id for a file. Two hard links share one inode.
- **hook**: a script Claude Code runs on an event, such as after a tool call (PostToolUse) or at session start.
- **Haiku**: Anthropic's smallest, cheapest model, used here for search helpers.
- **Cortex Code**: Snowflake's agent CLI. borg's instructions and commands must work there too.

## The short version

Think of a year of Claude Code work as a library. The reference shelf is small and well labeled: 673 checkpoints, 143 plans, the research reports and the memory files, about 9 MB in all. Next door sits the archive room: 2 GB of session transcripts, boxed by date. When we opened the boxes, less than 1% of what was inside was conversation. About 40% was copies of API requests, a quarter was hook output and skill listings, and most of the rest was tool output. The books are in there, wrapped in a lot of packing material.

Today the agent finds things by walking the stacks with a flashlight (`rg`). The flashlight is not the problem: it sweeps all 2 GB in 0.1 to 0.3 seconds. The problem is what it carries back to the desk. One broad search for a single topic brought back about 42,000 tokens of raw lines, where a ranked top five with short snippets came to about 330. The most expensive hunt we found was a helper agent that made 49 trips and used 1.52 million tokens of cumulative context, then came back with a partial answer.

There was also a shredder. Claude Code deletes transcripts after `cleanupPeriodDays`, which defaults to 30 and was never set on this machine, so only 58 of 1,644 transcript files were older than 31 days. A checkpoint flagged it in August and it slipped. It is now set to 365 (done 2026-12-10), and the recommendation below adds a second copy that a vendor setting cannot shred.

We then tested a card catalog against a disciplined flashlight on this machine's own history: 10 questions written by an agent that never saw the catalog, all phrased in different words than the sources use, answered by Haiku helpers and graded blind. The catalog (an FTS5 index) took half the trips (29 tool calls against 60), named the right source 9 times out of 10 against 5, and used 39% fewer tokens. On plain correctness it was 6 against 5, which at ten questions is too close to call, and the catalog's two misses taught the most useful lesson: both came from reading the card instead of the book. So the catalog we recommend always prints the page number and tells the agent to open the page before quoting it.

We chose not to build three things the bigger memory tools reach for. Semantic search went first: the retired cairn service measured cross-project semantic recall at the level of a coin flip, while stemmed keyword search pointed to the right source for 9 of 10 deliberately reworded questions here. An LLM summary layer went next, since the literature finds summaries drop exactly the details people later search for, and one benchmark saw maintained memory stores miss more than half of their updates. We also skipped anything with a daemon, because every tool we found with a background service came with its own list of silent failures.

## Recommendation

**Adopt B′: a disposable FTS5 catalog behind one `borg recall` command, over a raw transcript archive that borg owns.** It keeps native files as the source of truth (the catalog rebuilds from them, and the archive is the native files themselves), adds no daemon and no runtime beyond `sqlite3` and the Python standard library, and works from Cortex because it is a plain command. Estimated at two to three sessions including tests, with the archive sweep alone shippable in the first.

The components, written as done criteria:

1. **Raw archive, no extractor.** A sweep at SessionStart (run detached), PreCompact and SessionEnd hard-links every transcript into a borg-owned folder on the same volume, outside any `projects/` directory. That includes the `*.jsonl.superseded-*` files Claude Code sets aside when it rewrites a session.
   - It never drops an archived inode: when a session's inode changes, the new file gets a new name keyed by session and inode.
   - Links go through a temp name plus rename, so parallel sweeps cannot race.
   - A cross-volume failure (EXDEV, for example from inside a devcontainer) fails loudly.
   - A hard link uses no disk until Claude Code deletes the original. Tested 2026-12-10 on this session's own transcript: after several turns of appends, the inode was unchanged and the link showed the same growing size.
   - The canary watches the archive, not the source: live transcripts older than the last sweep that still have a link count of 1, and how long ago the last sweep ran. Both surface in the borg briefing, not only in a log.
2. **A catalog that updates in place.** `borg recall` keeps an FTS5 file in the cache directory, built from the archive plus every repository's checkpoints, `docs/plans`, `docs/research`, `learned.md`, memory files and handovers.
   - When a file's path, inode, size or modification time changes, its rows are deleted and re-extracted in one transaction with a busy timeout. A trailing line with no newline yet is skipped.
   - Whole-file extraction ran at about 400 MB/s in the probe, so re-reading the few changed files costs about a second.
   - Building into a temp file and renaming it is kept only for the full rebuild after an extractor change, under a lock. SQLite's docs call renaming an open database undefined behavior.
   - Messages dedupe by uuid, and tool-call rows rank below prose.
   - The calling session (`CLAUDE_CODE_SESSION_ID`) and its subagent files are left out.
3. **Small, cited output.** At most five hits, each with a date, kind, repository, pointer and a snippet of 300 characters or fewer, about 2 KB in all. Filters for repository, date range and kind handle "what did we decide in October". Every result ends with the `borg recall show <pointer>` command, which prints a bounded span of the source, and the always-loaded line says to run it before quoting a number.
4. **Present without being remembered.** One always-loaded line names `borg recall`. Beneath it sits a two-line corpus map and `rg` recipe that list the hidden `.borg` roots (a plain `rg` skips hidden directories and silently misses every checkpoint), so the fallback is right when the agent reaches for the flashlight anyway. Cortex's always-loaded rules carry the same lines. A PostToolUse hook nudges when Bash or Grep scans past-session paths by hand.
5. **Measured, with written triggers.** Every `borg recall` call and every nudge is logged, following the `memory-hits.log` pattern.
   - After 4 weeks, adopt Option E's prompt trigger if organic calls are near zero or nudges outnumber calls.
   - Retire the catalog if it goes unused for 8 weeks.
   - Retire the transcript half if Anthropic ships a model-facing tool for searching past sessions.
   - Before calling it done, run a small invocation eval in Claude Code and in Cortex: give the model recall-shaped tasks with only the always-loaded line, and record whether it calls `borg recall`.
6. **Purge and privacy.** Transcripts can hold credentials in plaintext, and an archive quietly outlives `claude purge` and session Delete.
   - `borg recall purge` removes archive links and catalog rows by session, by project or all at once.
   - The always-loaded docs say plainly that Claude Code's own delete no longer removes the data.
   - The archive gets a written retention policy before December 2027, when the 365-day setting starts deleting originals and the archive starts holding about 2 GB a month.
7. **Build order.** Archive sweep and transcript catalog first, since that is where the probe showed the catalog's advantage. Documents last, and the usage log decides whether they earn it: on the real past hunts, which lived mostly in small markdown files, `rg` did as well.

What this record does and does not claim: B′ is backed on efficiency (half the calls, 39% fewer tokens) and on pointer accuracy (9 of 10 against 5 of 10). It is not backed on answer correctness, which tied within noise. Whether the agent will call the tool unprompted is untested until item 5's eval runs.

## Options

Full blocks, with how each works, tradeoffs, estimates and diagrams, are in [options.md](options.md).

| Option              | Idea                | Outcome       |
|---------------------|---------------------|---------------|
| A. Shaped grep      | Better flashlight   | Folded into 4 |
| B. FTS5 catalog     | Card catalog        | Chosen        |
| C. Ledger files     | Photocopy the pages | Superseded    |
| D. qmd + cass       | Buy semantic search | Not adopted   |
| E. Triggered recall | Catalog speaks up   | Deferred      |

- C was the contradiction-forge answer to "the catalog must be disposable, but the books get shredded". The blind review found a cheaper way to hold both: hard-link the native files, which keeps durability without an extractor whose bugs would persist.
- E was the forge answer to "always present, but not paid for every turn". It waits on item 5's usage numbers.

## Council and dissent

**Product Strategist.** The tracks split the problem into two halves. One is loss: the vendor default shredded transcripts at 30 days, and T3 found deletion reports even with retention set high. The other is cost: T5 found recall is rare (239 tool calls touching transcript files, in 37 of 1,650 files) and usually cheap, with one expensive pattern, the 49-call helper. A answers neither half at scale, D buys paraphrase recall that nobody measured as the failure, and B answers cost. Something has to answer loss too.

**Technical Realist.** B is small: the probe built both catalogs on stock `sqlite3` in 0.6 and 5 seconds. What breaks first is the extractor, since Anthropic calls the transcript format internal and 40% of the bytes are a record type that did not exist a few months ago. Tool-call rows were 86% of the catalog, and T5 saw its own searches rank near the top, so self-exclusion and down-weighting are required. My real worry is the probe's two confident wrong answers: a catalog that makes snippets cheap makes over-reading cheap too. D adds Node or Bun, Rust binaries, 2 GB of models and Homebrew SQLite, each an upgrade that can break and that Cortex also has to reach.

**User Advocate.** Noah works entirely inside Claude and never in a bare terminal, so the agent has to reach for this unprompted. Vercel found an on-demand skill skipped in 56% of cases while an always-loaded index scored 100%. Every answer also needs provenance: a date and a file. I formally disagree with E as a default: its keyword trigger injects text on every false positive, which is an attention tax for someone with ADHD, and it cannot see needs that arise mid-task. Logged as a named risk.

**Pragmatist.** The 80/20 is B's minimum version. I kill D, and not for effort: qmd and cass each keep their own copy of the data with their own lifecycle, which breaks "files are the source of truth", and their headline capability is the one cairn measured at the null baseline. I argued C could wait because retention went to 365 today. (The blind review overturned this point; see below.)

**Recommender** (before the reviews). B, as one command over a disposable catalog, with a one-line always-loaded rule and a PostToolUse nudge; C deferred, E not adopted, D not adopted. The strongest dissent is the Realist's: snippets invite over-reading. The answer is to make the right move the cheap one: every result carries a pointer and ends with the `show` command, and the always-loaded line says to open the source before quoting a number.

### Blind review

The first reviewer saw the problem, the options and the pick, but not the council's reasoning. Verdict: **revise**. Its strongest objection, verbatim:

> The probe puts the index's whole correctness lead in the transcript tier: on the six real-hunt and old-decision questions, rg answered 5 correctly and FTS 4. Yet the chosen scope puts off the one component that keeps that tier from being silently deleted. Issue #41458 (cleanupPeriodDays ignored) is still open as of 2026-12-03, with its causes still unknown, and deletion cannot be undone, so a trigger that fires once loss is seen fires after the data is gone.

Changes adopted from that review, all now in the Recommendation:

- durability now, as a hard-link archive instead of deferred ledgers;
- per-file indexing instead of a full rebuild that the calling session's own appends would trigger on every query (5 s today, roughly a minute at a year's retention), later simplified by the re-review;
- Option A's corpus map kept as the fallback;
- usage logging with written triggers for E and for retirement;
- an invocation eval in Claude Code and Cortex;
- transcripts first in the build order;
- claims limited to efficiency and pointer accuracy;
- the off-the-shelf tools named and passed over below.

The re-review (a fresh reviewer, same blind setup) returned **revise** again, this time at patch level. It found no better option ("B-prime is the right family") and no fatal flaw, but it caught five defects, several of them introduced by the first round's fixes. Its strongest objection, verbatim:

> Once the hard-link archive exists, a drop in live transcripts is no longer data loss. The specified canary (live count, oldest file age) therefore watches something that no longer matters, while the one remaining way to lose data goes unwatched: a detached SessionStart/PreCompact sweep that quietly stops linking (cross-volume EXDEV, hook not loaded, exits 0).

All five patches are now in the Recommendation:

- whole-file re-extraction of changed files instead of reading appended bytes, which removes the partial-line and same-inode-rewrite hazards that hit episodic-memory (its issue #193);
- in-place SQLite updates, with the temp-file rename kept only for the full rebuild;
- an archive that never drops an inode, also sweeps `*.jsonl.superseded-*`, links through a temp name and fails loudly on EXDEV;
- a canary that watches archive coverage and surfaces in the briefing;
- `borg recall purge`, a privacy note and a retention policy due before December 2027.

The reviewer also cut the appended-bytes machinery as over-built: the one expensive hunt on record cost roughly $0.02 to $0.15 in cache reads, so the case for building rests on answer quality and pointers, and throughput savings at those prices are pocket change. We stopped at two rounds on purpose. Borg's own measurement of its review loop found 0 of 16 reviews came back with zero findings and 89% of blocking findings were introduced by the previous round's fixes, so a third round would mostly review the second round's patches. The patches are small and mechanical, and the build's tests are the right place to catch what remains.

### Citation check

An independent verifier fetched the source for each of the 11 load-bearing claims and searched for the exact quoted words. 10 were verified on the first pass. C11 (the 30-day retention default) failed: the default is stated on a different docs page than the one cited. It was re-sourced to `code.claude.com/docs/en/settings-reference` and re-checked by a fresh verifier: **verified**. The entry reads "Set how many days Claude Code keeps session transcripts and other application data before deleting them," with "Default: 30" in its bullet list. The verifier noted one caveat the claim leaves out: sessions started or last continued in Claude Desktop or Cowork follow a separate limit (`desktopSessionCleanupPeriodDays`). The deletion runs in the background after a session starts and prints nothing, so nothing on screen ever announced the loss. Final tally: 11 of 11 verified.

## Track findings

Four web tracks ran on the research-analyst agent and one measurement track ran locally. Source records are in [tracks/](tracks/).

**T1, index engines.**

- Every serious engine can run as a disposable cache. `rg` needs no index. FTS5 ships with `sqlite3`. Tantivy tools (cass, ck) add fuzzy matching. qmd and episodic-memory add vectors inside SQLite.
- Zoekt, Meilisearch and Typesense fit poorly. Zoekt's index runs about 3x the corpus and it skips files over 2 MiB. Meilisearch drops words past 65,535 positions. Typesense holds 2 to 3x the text in RAM.
- Cleaning up a transcript before indexing it matters more than which engine indexes it. The FTS5 docs measure an index at 45%, 21% or 8% of the source size, depending on its detail setting ([sqlite.org/fts5](https://sqlite.org/fts5.html)).

**T2, retrieval evidence.**

- Corpus size decides the method. A 2026 scaling study found a grep-and-read agent falls behind plain BM25 above about 10 million corpus tokens (30.7 against 50.5). Swapping grep for a ranked BM25 tool lifted the same agent from 36.9 to 69.4 ([arXiv 2607.26497](https://arxiv.org/html/2607.26497v3)).
- Our prose is about 5 to 10 million tokens and growing under 365-day retention, so it sits near that crossover.
- Hybrid search cuts retrieval failures by 49%, and by 67% with reranking ([Anthropic](https://www.anthropic.com/news/contextual-retrieval)). The same post advises skipping retrieval entirely below about 200,000 tokens.
- Cognition found that polluting the main agent's context hurts more than missing some of it ([swe-grep](https://cognition.com/blog/swe-grep)).

**T3, precedent.**

- No documented native tool lets Claude search its own past Claude Code sessions.
- The open-source tools converge on one shape: a compact hit list, then a fetch by id.
- claude-mem (about 122k stars) runs a daemon and an LLM observer, and its issues show capture stopping silently. One n=3 test found it recalled a decision 3 times out of 3, but at about 5,200 extra tokens per request, which "cost more tokens than re-typing the rule" ([HackerNoon](https://hackernoon.com/claude-mem-tested-perfect-recall-but-at-a-cost-of-5200-tokens-per-request)).
- episodic-memory's issues read like a list of this corpus's risks: oversized files, rewritten transcripts, an index silently corrupt for months.
- Lighter tools (omnirecall, agsearch, search-claude-history, cass) are a CLI over SQLite FTS5 or a scan at query time. None of them indexes borg's markdown, which is why we pass them over and build on borg's tested JSONL parser (`borg_core/spend/parse.py`).

**T4, shaping the corpus.**

- Use derived text as extra search keys, never as a replacement for the source. LongMemEval found that adding extracted facts to the key while returning the raw text raised recall by 9.4% and accuracy by 5.4% ([arXiv 2410.10813](https://arxiv.org/html/2410.10813)).
- A 2026 factorial study found the retrieval method moved accuracy by 20 points, against 3 to 8 points for the write strategy. Raw chunks with no LLM calls matched or beat summaries ([arXiv 2603.02473](https://arxiv.org/abs/2603.02473)).
- Maintained memory stores mostly fail by omission, with rates above 50% ([HaluMem](https://arxiv.org/html/2511.03506v3)).
- An always-loaded pointer index beats a tool the agent must choose to use: 100% against 53%, with the skill never invoked in 56% of cases ([Vercel](https://vercel.com/blog/agents-md-outperforms-skills-in-our-agent-evals)).
- SessionEnd hooks get 1.5 seconds by default, so index work has to be detached or lazy ([hooks docs](https://code.claude.com/docs/en/hooks)).

**T5, this machine.**

- `rg` over all 2.03 GB takes 0.1 to 0.3 seconds.
- Prose is 0.85% of transcript tokens: 4.3 million of 507 million.
- Of 4,553 tool calls that touched past-session paths, only 239 hit transcript files directly.
- The FTS5 prototype built in 0.35 s over the documents and 1.4 s over one project's transcripts, and answered queries in 0.2 to 2 ms.
- Including tool-call text multiplied the index 6x, and the agents' own searches then outranked the prose.

## Methodology and limits

- **Shape.** Decision-design mode: prior work catalogued and quarantined first, then five from-zero tracks (capped at five), one empirical probe, a five-persona council, a blind review, a revision and a re-review, and an independent citation check.
- **Probe size.** n=10, one run per arm, and the grader did not open the source files. The correctness gap is directional at best. The full question set holds private details and stays out of this public repository.
- **Hard-link test.** It covered ordinary appends only. Whether compaction or `/resume` rewrite a transcript in place is untested. A hard link shares the original's bytes, so an in-place truncation (the opt-in `CLAUDE_CODE_TRANSCRIPT_LOCAL_GC` trims some non-interactive transcripts) would reach the archive too. That is why the sweep keeps every inode it has seen, picks up the `.superseded-*` files, and the canary watches archive coverage.
- **Invocation.** NO PRIMARY EVIDENCE that the main agent will call `borg recall` unprompted; that is what item 5's eval exists to measure.
- **Scale.** The 10-million-token crossover comes from one 2026 study. Our corpus is near it today, not past it.

## Prior work

Catalogued before any option was generated, then quarantined: [prior-work.md](prior-work.md). The short list is brute-force `rg`, the retired cairn knowledge graph, borg checkpoints with SessionStart injection, Claude Code auto-memory, handovers, raw transcripts under a 30-day default, borg's own JSONL readers, and the curated decision logs. The lesson carried forward from cairn shaped every option: build capture that derives from something the agent already writes, and never ask the agent to volunteer it.
