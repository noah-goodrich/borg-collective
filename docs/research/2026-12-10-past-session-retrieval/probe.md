Generated: 2026-12-10

# Probe: shaped ripgrep vs a SQLite FTS5 index, on this machine's own history

A small, blind-graded test run during the decision-design study. It answers one question: on Noah's real corpus, does a ranked full-text index find past-session facts better or cheaper than well-shaped `rg`?

## Setup

- **Frozen corpus.** 1,910 markdown files (all repositories' `.borg/checkpoints`, borg-collective `docs/plans` and `docs/research`, `learned.md`, every `memory/` directory, handovers) and 1,642 transcript files (2.03 GB). The research session running the probe and this study's own folder were excluded; the build confirmed 0 leaked rows.
- **Indexes.** `docs.db`: 9,432 heading chunks, built in 0.59 s, 19.2 MB (2.1x source). `tr.db`: 58,156 rows of human prompts, assistant text and tool-call commands, built in 5 s, 51.6 MB (2.5% of source). Stock `sqlite3` 3.54 and stdlib Python, `porter unicode61` tokenizer.
- **Questions.** 10, written by a separate agent that never touched an index. 3 real past hunts recovered from transcripts, 3 decisions older than 30 days, 2 facts only in recent transcripts, 2 facts from other repositories. All 10 deliberately paraphrase the source wording. The full set holds private details and stays out of this public repository.
- **Searchers.** Haiku, medium effort, at most 8 tool calls per question, two batches of 5 per arm. Arm FTS: `sqlite3` queries with `snippet()`, then one bounded read. Arm RG: `rg` with count-first, column caps and `-o` windows, no index.
- **Grader.** Sonnet, high effort, shown the two arms as "arm 1" and "arm 2" with no method names.

## Results

| Measure             | FTS  | RG   |
|---------------------|------|------|
| Correct             | 6    | 5    |
| Partial             | 2    | 1    |
| Wrong               | 2    | 2    |
| Not found           | 0    | 2    |
| Right pointer       | 9    | 5    |
| Tool calls, total   | 29   | 60   |
| Input tokens, total | 4.38M | 7.21M |
| Output tokens       | 39K  | 77K  |
| Tool-result tokens  | ~16K | ~20K |

By question type:

- **Real past hunts** (answers mostly in small memory files): FTS 2 of 3, RG 3 of 3.
- **Old decisions**: FTS 2 correct and 1 partial, RG 2 correct and 1 wrong.
- **Recent transcript-only facts**: FTS 1 correct and 1 partial, RG 1 partial and 1 not found.
- **Other repositories**: FTS 1 of 2, RG 0 of 2. Both arms missed the same question.

## What it shows, and what it does not

- The index halved tool calls (29 vs 60) and cut input tokens by 39%. Most of each searcher's input is a fixed ~70K-token base context, so the token gap mostly tracks the call count.
- Shaped `rg` returned compact output (~20K tokens of results over 10 questions). The study's other measurement found unshaped `rg` returning ~42K tokens for a single broad query. Shaping already captures most of the per-call saving; the index's gain is fewer calls and better pointers.
- `rg` held its own on small markdown sets and lost on the transcripts, which matches the literature: grep is fine on small corpora, and ranked search wins at scale.
- Both FTS wrong answers came from over-reading snippets (one invented a number, one misread a thread). A search tool must make "read the source span before quoting it" the cheap default.
- Limits: n=10, one run per arm, no repeat runs, and the grader did not open the source files. Treat the correctness gap (8 useful vs 6) as directional; the call-count and pointer gaps are larger and more trustworthy. Tool-call rows were 86% of transcript rows and were not down-weighted, so the FTS arm ran untuned.
