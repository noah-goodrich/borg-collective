# Directive: Recall catalog design (R2)

*Parent plan: 2026-12-10-past-session-recall*
*Filed: 2026-12-10 · Status: Proposed*

*Revised 2026-12-11 after the scaling and cairn review. Revised 2026-12-12 with Noah's decisions: `BORG_RECALL_DENY=0` ships, no keep-or-kill verdict, a retro for every miss, and the PR split.*

**tl;dr** — The parent directive says what `borg recall` does but not how its database, sync and queries are built, how fast they must be, how the agent is made to use it, or how anyone will know whether it works. This document specifies all five. Adoption is hardwired: a PreToolUse hook denies hand-grepping of past transcripts and names the command, because cairn showed that nudges and prose never reach compliance. Bm25 ranking costs time in proportion to the most common query term, so broad single-word queries are refused and only the matched set is ranked; that step is unmeasured and gated by a bench. A briefing check stops the catalog from going stale silently. There is no keep-or-kill verdict: four diagnostic numbers get a data review after a week, and every miss gets a retro that finds the root cause and fixes it by PR.

## Problem

- **The parent leaves R2's internals open.** It fixes the command, the output size and the extractor's whitelist. It does not name the tables, the sync algorithm, the query, a latency budget or a way to measure answer quality.
- **Two parts of the reviewed design do not hold up at a year's volume.** Measured on 2026-12-10:
  - Whole-file re-extract on every change: the largest transcript (137 MB) takes 990 ms to parse, and rewriting its 1,378 rows takes 871 ms today and 1,669 ms at 16 times.
  - A full walk of `~/.claude/projects` to find changes takes 115 to 150 ms today. The tree holds 4,780 files in 1,313 project directories, of which 1,658 are transcripts. Under 365-day retention it holds about 12 times as many transcripts by December 2027, and the walk grows with it, to an estimated 1.5 s. (Earlier runs the same day measured 0.8 to 1.3 s; three idle reruns did not reproduce that.)
- **Ranked queries grow linearly with the most common term, not with the match count.** Bm25 ranking walks the full posting list of every query term. Median query times, today (58,156 rows) against 16 times (930,496 rows, the same rows copied; re-run independently within 2x, with exact match counts), measured 2026-12-10 and 11:

| Query | Today | 16x | Growth |
|-------|-------|-----|--------|
| `cleanupPeriodDays` | 0.043 | 0.106 | 2.5x |
| `cairn decommission` | 0.065 | 0.179 | 2.7x |
| `california` | 0.10 | 0.67 | 6.7x |
| `borg retire` | 0.82 | 12.0 | 14.7x |
| `pr merge` | 1.8 | 27.6 | 15x |
| `california collect` | 0.62 | 9.73 | 15.7x |
| `privat collect` | 3.1 | 50.2 | 16x |
| `the` | 6.1 | 113.6 | 18.5x |
| `borg` (38.7% of rows) | 14.2 | 250.8 | 17.6x |

  - Times are milliseconds. A query with only rare terms barely grows; a query that contains one very common term grows 16-fold, whatever it matches.
  - Cost follows the most common term. `california collect` has 96 matches and takes 9.7 ms at 16 times, because `collect` is in 35% of rows. `california` alone has 560 matches and takes 0.67 ms.
  - The same `MATCH` with `ORDER BY rowid LIMIT 200` and no rank takes 0.06 to 0.14 ms, and `count(*)` 0.04 to 0.12 ms. The ranking is the cost, not the match.
  - These are warm medians on one open connection. `borg recall` opens a fresh connection per call, and a re-run on 2026-12-11 at 16 times measured the first query 1.6 to 2 times slower (`borg` 454 ms first against 276 ms warm; `pr merge` 63 ms against 31 ms). An earlier run with a cold disk cache hit 1,274 ms. Latency targets apply to the first query on a fresh connection.
  - Linear extrapolation to 80 times (about 5 years) is NOT measured: `borg` about 1.26 s, `the` about 572 ms, two common words about 251 ms, `pr merge` about 137 ms, `borg retire` about 60 ms, a rare word with a very common one about 49 ms, rare words alone 0.4 to 3.4 ms.
- **Prose and nudges did not get cairn used.** Cairn's cross-project recall ran at 0.2 to 0.4%, the same as the null baseline, while retrieval itself worked (90.3% hit). Voluntary agent write surfaces sat near zero (`mark_pattern_applied` 0 of 827). Three keep-or-kill gates produced no kill decision. Ingestion stalled on 2026-07-09 and nothing noticed. SessionStart injection fired 98.9% of the time in July and still produced no value. The post-mortem's own conclusion was that "the mechanism cannot be a nudge" (`2026-08-05-post-cairn-strategy.md`, cairn repo). A PostToolUse nudge plus a wait-and-see trigger repeats that design.
- **Nothing yet records whether recall is used or right**, and nothing would notice if the catalog stopped updating. The parent's adoption triggers need a log that does not exist, and an ingestion stall like cairn's would pass silently.
- **Recall is not a token saving.** All file exploration is 2.2% of session tokens, and 90.2% of cache_read is the conversation re-reading itself. Recall's value is finding the right source and keeping history, not cutting the token bill.

## Solution

### Where everything lives

| File | Kind | Owner |
|------|------|-------|
| `<state>/transcripts/` | durable | R1 sweep |
| `<cache>/recall.db` | disposable | R2 sync |
| `<state>/recall/usage.jsonl` | durable | R2 calls |
| `<state>/recall-eval/` | durable, private | evals |

- `<state>` is `paths.state_root()`: `${XDG_STATE_HOME:-~/.local/state}/borg`. `<cache>` is a new `paths.cache_root()`: `${XDG_CACHE_HOME:-~/.cache}/borg`.
- Deleting `recall.db` loses nothing. The next call rebuilds it from the archive.
- The usage log is the evidence for the data review and the retros. That is why it lives in state, not in the disposable catalog. `borg recall purge --all` removes it too.

### Database

`recall.db` is SQLite in WAL mode with an external-content FTS5 table. Text is stored once, in `records`. `records_fts` holds only the search index, and two triggers keep it in step.

```sql
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
-- schema_version, extractor_version, built_at
CREATE TABLE files(
  id             INTEGER PRIMARY KEY,
  path           TEXT UNIQUE NOT NULL, -- archive name
  project        TEXT NOT NULL,        -- projects/<dir>
  session        TEXT NOT NULL,
  parent_session TEXT,                 -- subagent files
  inode          INTEGER,
  size           INTEGER,
  mtime_ns       INTEGER,
  indexed_bytes  INTEGER, -- end of last complete line
  tail_hash      TEXT     -- sha1 of the 256 bytes before it
);
CREATE TABLE records(
  id      INTEGER PRIMARY KEY,
  file_id INTEGER NOT NULL REFERENCES files(id),
  line    INTEGER NOT NULL, -- 1-based JSONL line
  part    INTEGER NOT NULL, -- content block in that line
  ts      TEXT,             -- ISO-8601 UTC
  role    TEXT NOT NULL,    -- user | assistant | tool_use
  uuid    TEXT,             -- transcript record uuid
  body    TEXT NOT NULL
);
CREATE TABLE term_df(
  term TEXT PRIMARY KEY, -- stemmed, as FTS5 stores it
  df   INTEGER NOT NULL  -- rows containing it
) WITHOUT ROWID;
CREATE INDEX records_file ON records(file_id);
CREATE UNIQUE INDEX records_uuid ON records(uuid, part);
CREATE VIRTUAL TABLE records_fts USING fts5(
  body, content='records', content_rowid='id',
  tokenize='porter unicode61'
);
CREATE TRIGGER records_ai AFTER INSERT ON records BEGIN
  INSERT INTO records_fts(rowid, body)
  VALUES (new.id, new.body);
END;
CREATE TRIGGER records_ad AFTER DELETE ON records BEGIN
  INSERT INTO records_fts(records_fts, rowid, body)
  VALUES ('delete', old.id, old.body);
END;
```

- **Dedupe:** `INSERT OR IGNORE` on `(uuid, part)`. A resumed session that copies earlier lines into a new file adds no duplicate rows.
- **Rowid order is time order.** Sync inserts in file-modification order, and a full rebuild sorts files by mtime first. The recent-window fallback below depends on this.
- **`term_df` is a cache of document frequencies, rewritten at sync.** A full `fts5vocab` scan took 0.05 s for 20,989 terms at today's volume. A live `fts5vocab` lookup per term is linear in the corpus (`collect` 4.31 ms at 16 times), so the query path never does one. The detached sync rebuilds the table when the row count has moved more than 5% since the last build; the query path reads one primary-key row per term. A query term is stemmed the way FTS5 stems it, by indexing the term into a one-row in-memory FTS5 table with the same tokenizer and reading the vocabulary back, so there is no Python Porter.
- **Pointers are the first 12 hex digits of the record uuid.** They survive a rebuild, unlike rowids. `show` resolves one with a range scan on `records_uuid` (0.23 ms at 16 times).

### Sync: keeping the catalog current

Each call runs a bounded top-up before it queries. The three R1 hooks (SessionStart detached, PreCompact, SessionEnd) also run the same sync, detached after the archive sweep, so the query path usually finds little to do.

```
discover  stat every project dir and subagents dir;
          list only dirs whose mtime moved since last sync
          (1,313 + 60 dirs: 3 to 12 ms)
check     stat files the manifest marks hot (changed in
          the last 48 h) plus new ones (304 files: 2 ms)
per file  same inode, size, mtime  -> skip
          grew, tail_hash matches  -> APPEND: parse from
                                      indexed_bytes
          shrank or tail mismatch  -> REWRITE, detached only:
                                      delete rows, re-extract,
                                      log a rewrite event
          caller's own session     -> indexed like any other (retro 35008e7a)
stop      when the 500 ms sync deadline passes; leftovers
          go to the next call or hook, and the output says
          "N files not yet indexed"
```

- **APPEND** is the normal case, because transcripts are append-only. Its cost is the new bytes only: about 8 ms per MB to parse, and 74 to 78 ms to commit a 40-row turn at either scale.
- **REWRITE** happens only when a file changed in place: an in-place trim such as `CLAUDE_CODE_TRANSCRIPT_LOCAL_GC`. It costs 0.9 to 1.7 s, so it never runs on the query path. The call marks the file stale, and the next detached sync rewrites it. Each one writes a `rewrite` event to the usage log, because it is the open risk the parent names.
- APPEND commits in chunks of 200 rows and checks the deadline between chunks, so a long backlog stops cleanly at a line boundary.
- A trailing line without a newline is never indexed. `indexed_bytes` stops before it, and the next sync picks it up.
- **The detached hook sync also stats every known file**: one walk, 115 to 150 ms today. That catches a file outside the hot set that starts growing again, which the query path's 48-hour window would miss until the next hook.
- **Writers take `BEGIN IMMEDIATE` with a 100 ms busy timeout on the query path.** If another process holds the write lock, the call skips sync and answers from the current snapshot. WAL readers never block.
- **Full rebuild** runs only for a missing database or a new `extractor_version`. It runs detached, into a temp file under a lock, then renames into place. Until it finishes, `borg recall` prints the `rg` recipe and says the catalog is building. Bulk load measured 1.3 s today and 42 s at 16 times; extraction adds about 5 s today (the probe built 2 GB in 5 s) and an estimated 80 s at 16 times.

### Query

```
borg recall <terms> [--since D] [--until D] [--repo R]
                    [--role user|assistant|tool] [--raw]
borg recall show <pointer> [--context N]
```

1. **Terms.** Each term is double-quoted, so `-`, `/` and `.` stay literal, and terms are joined with AND. With zero hits, the query is retried with OR and the header says "matched any term". `--raw` passes FTS5 syntax through.
2. **Too broad (a).** A query of one term whose `term_df` document frequency exceeds 5% of rows is refused. It prints the match count and the newest 5 matches by rowid, unranked, and says to add a term or `--since`. This path costs 0.03 to 0.09 ms, and it is never ranked, so the worst single-word query stops growing with the corpus. Multi-word queries are not refused.
3. **Candidates (b).** Rank only the matched set. Fetch the matching rowids unranked (`ORDER BY rowid DESC`, capped at 5,000 rows, a proposed figure), then score those rows with bm25 computed in the process from the cached `term_df` counts, the row's term counts and its length. Keep the top 200, or 2,000 with filters. This replaces the full posting-list walk of FTS5's `ORDER BY rank`. It is unmeasured, so it is an acceptance criterion with a bench gate (see below). Until it passes, this step runs FTS5's `ORDER BY rank LIMIT`, which is the form of the SQL shown.
4. **The stopwatch is a backstop only.** The candidate step runs under a 250 ms deadline: `set_progress_handler` interrupts the statement. On interrupt, the same query reruns on the newest 150,000 rows (`rowid > max - 150000`, about two months at today's rate). It measured 65 to 117 ms at 16 times and runs under its own 150 ms deadline. If that trips too, the newest five matches come back (0.6 ms). The header says which path answered and suggests adding a term or `--since`. The stopwatch bounds the damage; it is not the scaling answer, because a query that trips it has lost its ranking.
5. **Rerank and filter.**
   - Tool-call rows are down-weighted (bm25 × 0.5, since bm25 is negative).
   - The calling session and its subagents are searchable, except their own `borg recall` calls (retro 35008e7a).
   - Date, repository and role filters apply here.
   - Each session keeps at most 2 hits.
6. **Snippets** for the final 5 only, cut to 300 characters.

```sql
WITH c AS (
  SELECT rowid AS id, rank AS bm FROM records_fts
  WHERE records_fts MATCH :q AND rowid > :floor
  ORDER BY rank LIMIT :cap
), s AS (
  SELECT r.id, r.uuid, r.ts, r.role, f.project, f.session,
         c.bm * CASE r.role WHEN 'tool_use' THEN 0.5
                ELSE 1.0 END AS score
  FROM c JOIN records r ON r.id = c.id
         JOIN files f ON f.id = r.file_id
  WHERE f.session != :self
    AND COALESCE(f.parent_session, '') != :self
    AND r.ts >= :since AND r.ts < :until
), k AS (
  SELECT *, ROW_NUMBER() OVER (
    PARTITION BY session ORDER BY score) AS n FROM s
)
SELECT * FROM k WHERE n <= 2 ORDER BY score LIMIT 5;
```

Output is at most 5 cards and 2 KB:

```
recall: 5 of 37 hits for "cairn retire" (fresh, 0.21 s)
1 2026-08-08 assistant borg-collective 3f9a1c2e7b01
  ...we [retire] [cairn]: cross-project recall sat at...
2 2026-08-11 user borg-collective 8be0d4417c2a
  ...
open one: borg recall show <pointer>
```

`show` prints the record's text, the user prompt before it and the assistant text after it. It is capped at 4 KB and headed by the archive path and line, so `sed -n '<line>p'` can check it.

### Adoption: a hook that denies, not a nudge

The agent will not choose `borg recall` by prose. Cairn's adoption by prose and nudge never reached compliance, so R2 ships with a hook that makes the manual route unavailable and names the right one.

- **Hook:** a PreToolUse hook on Bash, Grep, Glob and Read in the main session. It denies a call whose path or command names `~/.claude/projects/**.jsonl` or the transcript archive dir (`<state>/transcripts/`). It exits 2 with the reason on stderr, the pattern `hooks/borg-nanoprobe-guard.sh` already uses. The reason carries the exact command to run, `borg recall "<terms>"` and `borg recall show <pointer>`, so the denied agent has its next call written out.
- **Registered** through `HOOKS_JSON` in `build-plugin.sh`, as a plugin hook, and it ships in the same PR as the command. It logs a `deny` event to `usage.jsonl`.
- **Who stays allowed:**
  - Subagents and nanoprobes. The guard is scoped by `agent_type`, and main sessions carry none (see the `hooks/borg-chores-gate.sh` header). A payload with an `agent_type` passes.
  - `borg recall` itself. It reads the archive inside its own process, so no tool call names the path, and the hook never sees it.
  - Borg tooling. A command whose first word is `borg` or `drone` passes even when an argument names the path, as `borg recall purge` does.
  - Anyone who needs the raw files, such as a session building transcript tooling (the base rate below includes those): `BORG_RECALL_DENY=0` turns the deny into a logged event. Noah approved the switch on 2026-12-12, so it ships. The hook reads it only from its own process environment, which is set when the session launches, and never from a prefix in the command text, so the agent cannot use it to bypass the block. An override is logged as a `deny` event with `override: true`.
- **The PostToolUse nudge is dropped.** The parent's "nudges outnumber calls" trigger goes with it. A nudge is the mechanism cairn's post-mortem ruled out.
- **Option E (prompt injection) is rejected as an adoption fix.** Cairn's SessionStart injection fired 98.9% of the time in July and produced no value. Firing is not the problem; the agent not acting on it is.
- **The nanoprobe stays useful, as a multi-hop wrapper.** A question that needs several lookups (find the decision, then the PR it names) can run in a nanoprobe that calls `borg recall`. It is a wrapper over the command, not a substitute for it.
- **Cortex:** the CLI plus a line in Cortex's rules. The block is unverified in Cortex: its hook payloads use Claude-style names, but no deny has been exercised there. Until one is, Cortex adoption rests on a rules line, which is the mechanism that failed for cairn, so its numbers are reported separately.

### Freshness: it cannot go stale or die silently

Cairn's ingestion stalled on 2026-07-09 and nothing noticed for weeks. The briefing carries a catalog check, shown only when it fails (the thresholds are proposed):

- **Counts:** files in the archive against files indexed. A gap of more than 20 files, or any file older than a day, shows.
- **Last successful sync:** the sync writes `last_sync_ok` and `rows_extracted` to `meta`. A sync older than 24 hours shows.
- **Zero-yield alarm:** a sync that read new bytes from a non-empty archive and extracted zero rows is a failure, not a no-op. It is the signature of the format drift the parent names.
- Each line names the repair command, `borg recall rebuild`.

### Data review: four numbers, no verdict

There is no keep-or-kill verdict. Noah, 2026-12-12: "I don't think its a keep or kill verdict though - There is something here that we need to get working. If the current implementation isn't working, then we need to identify why and fix the bug or fill the gap." Cairn's three keep-or-kill gates produced no kill decision because nobody was asked; here the question is never whether to keep recall, only what to fix.

`bin/borg-memory-gate`, the existing daily launchd gate that already reports unattended (`memory-gate.log` has PASS lines through 2026-12-11), computes the four numbers from organic calls in `usage.jsonl` and reports them. It has no PASS, WARN or FAIL path and nothing can retire R2.

- **Review after 7 days.** Noah: "I'd like to review with even just a week's worth of data." He reviews the numbers through `borg recall stats` and one briefing line, which appears 7 days after the first organic call and stays until he marks the review done.
- **A failing number triggers a root-cause fix, never retirement.** A number below its reference value is a diagnostic: it says where to look, and the fix goes through a PR like a retro's.
- **The four numbers:** denies per week; recall calls after a deny; show-after-recall rate; deny-or-grep-after-recall rate.
- **Organic is counted apart.** Every logged call carries an `origin`: `organic` (a main session), `eval`, `subagent` or `cron`. Only organic calls count toward the four numbers.
- **Base rate (rough):** 22 of 213 main sessions from 2026-11-12 to 2026-12-10 ran a Bash, Grep or Glob over the transcript JSONL, about 10% or 5 a week. The count includes sessions building transcript tooling, so it overstates the need.
- **Reference values, as diagnostics, not gates:**
  - Denies per week: 2 or more. Under 2 means the need is below the base rate, or the hook is not firing.
  - Recall calls after a deny: at least 80% of denies are followed by a `borg recall` in the same session within 5 minutes. Under 50% points at the deny message, and the message is what gets fixed.
  - Show-after-recall: at least 40% of queries are followed by a `show` of their own pointer.
  - Deny-or-grep-after-recall: at most 30% of queries are followed, in the same session, by a deny.
- A hook that denies zero times in a week with sessions running is itself a failure of the hook, not a sign that nobody needed it. The review flags it for a root-cause fix.

### Performance budget

All figures are from `scratchpad bench2.py` and `bench3` on this Mac, 2026-12-10 and 11, Python's SQLite 3.53.4. The 16-times corpus is today's real rows copied 16 times. That scales every term's frequency evenly, so broad-query costs are an upper estimate. The 80-times column is linear extrapolation, not a measurement.

| Step | Today | 16x | 80x (est.) | Bound |
|------|-------|-----|------------|-------|
| zsh + Python start | 132-142 ms | same | same | fixed |
| discover + check | 14 ms | ~50 ms | n/a | sync |
| append a turn | 74 ms | 78 ms | n/a | sync |
| query p50 | 2.4 ms | 32 ms | n/a | 250 ms |
| query p95 | 18 ms | 370 ms | n/a | 250 ms |
| `borg` (ranked) | 14.2 ms | 251 ms | 1.26 s | refused |
| `the` (ranked) | 6.1 ms | 114 ms | 572 ms | refused |
| two common words | 3.1 ms | 50 ms | 251 ms | 250 ms |
| `pr merge` | 1.8 ms | 27.6 ms | 137 ms | 250 ms |
| `borg retire` | 0.82 ms | 12 ms | 60 ms | 250 ms |
| rare + very common | 0.62 ms | 9.7 ms | 49 ms | (b) gate |
| rare words only | 0.04-0.1 ms | 0.1-0.7 ms | 0.4-3.4 ms | none |
| too-broad refusal | n/a | 0.03-0.09 ms | same | none |
| window retry | n/a | 65-117 ms | n/a | 150 ms |
| show | 0.15 ms | 0.23 ms | n/a | none |
| full rebuild | ~6 s | ~2 min | n/a | detached |
| database | 38 MB | 604 MB | n/a | policy |

- **The ranked `borg` and `the` rows are what the refusal removes.** A single-word query over 5% df no longer ranks, so those two rows show what it would cost without step 2. The worst ranked query becomes two common words, about 50 ms at a year and an estimated 251 ms at 5 years, at the stopwatch. Step 3 is meant to lower the rare-with-common row; it is unmeasured.
- **Typical call:** about 265 ms at a year's volume: 140 ms startup, 14 ms discovery, 78 ms for one turn another session appended, and a 32 ms median query. It is about 190 ms when nothing changed since the last call. Today the same call takes about 230 ms, or 156 ms.
- **Hard ceiling:** 1.5 s on every call. Startup takes about 150 ms, the sync deadline is 500 ms, the query deadline 250 ms, the window retry under 150 ms, and snippets and rendering under 50 ms. The deadlines are code paths, so the ceiling holds at any corpus size.
- **Enforced four ways:**
  - The deadlines themselves, as a backstop. The refusal of broad single terms and the matched-set ranking are what keep queries cheap as the corpus grows.
  - Tier 1 tests: a tripped progress handler must produce the window retry, output must never exceed 5 hits or 2 KB, sync must parse only appended bytes, discovery must list only changed directories, and a single term over 5% df must be refused without ranking.
  - `borg recall bench --scale N`, which reproduces this table on the real corpus and is required in any PR that changes the schema, extractor or ranking. Its 80-times row stays an extrapolation until a corpus that size exists.
  - Runtime timings on every call. A briefing line appears when the p95 of the last 50 calls is over 1 s, or when more than 10% of them hit a deadline.

### Usage log: what gets recorded

Every call appends one line to `usage.jsonl`. Nothing leaves the machine. Query text is truncated to 200 characters.

```json
{"ev": "query", "ts": "2026-12-11T09:14:03Z",
 "call": "q7f3a", "session": "a1b2c3d4", "agent": "claude",
 "origin": "organic",
 "repo": "borg-collective", "q": "cairn retire",
 "filters": {}, "matches": 37, "relaxed": false,
 "deadline": false, "window": false,
 "hits": ["3f9a1c2e7b01", "8be0d4417c2a"],
 "ms": {"start": 148, "sync": 21, "query": 4,
        "total": 182},
 "index": {"rows": 61204, "stale_files": 0, "xv": 1}}
```

- Event types:
  - `query`;
  - `show` (the pointer, plus the call and rank it came from when the same session listed it);
  - `deny` (the PreToolUse hook blocked a manual read of past transcripts; it records the tool, the session and the `agent`, never the denied command's contents; an override under `BORG_RECALL_DENY=0` is the same event with `override: true`);
  - `rewrite` (an in-place change was detected);
  - `rebuild`;
  - `refused` (a single term over 5% df was refused as too broad).
- `agent` is `claude`, `cortex` or `shell`, read from the calling environment.
- `origin` is `organic` for a main session, otherwise `eval`, `subagent` or `cron`. The gate counts only `organic`.

### Quality: how we know the answers are good

`borg recall stats [--weeks N]` reads the log, with no model, and prints:

- **Adoption:** organic calls per week by agent, denies per week, and recall calls after a deny. These feed the data review above, which replaces the parent's "adopt E at week 4, retire after 8 weeks" triggers.
- **Zero-hit rate:** queries with no result even after OR relaxation.
- **Follow-through:** the share of queries followed by a `show` of one of their own pointers in the same session. The agent found something worth opening.
- **Opened rank:** the mean reciprocal rank of opened pointers. A good ranker puts the opened card first.
- **Reformulation:** a second query within 2 minutes with no `show` between them. The first query probably missed.
- **Deny after recall:** a `deny` after a `query` in the same session. Recall did not satisfy, and the agent went back to the flashlight. A hand-run `rg` that the hook does not catch is invisible; this metric undercounts.
- **Health:** p50 and p95 timings, deadline and window rates, stale files and rewrite events.

These are implicit signals: they show where recall struggles, not whether an answer was correct. Correctness comes from three scheduled evals, one per tier in `docs/agents/testing-tiers.md`:

| Eval | Tier | Graded by | Runs |
|------|------|-----------|------|
| fixture golden set | 1 | script | every PR |
| real golden set | 1, private | script | weekly |
| invocation | 2 | script | weekly sweep |
| answer probe | 2 | regex | weekly sweep |

- **Fixture golden set:** sanitized transcripts built the way Claude Code writes them, with labeled questions. Graded by recall@5 and MRR. It must also fail on a known-bad extractor that indexes attachments.
- **Real golden set:** `<state>/recall-eval/golden.jsonl`, private and never committed. It starts as the probe's 10 questions, each with expected pointers, and is graded by recall@5 and MRR. `borg recall eval` runs it locally because CI cannot see real transcripts. Results go to the eval history (`BORG_EVAL_HISTORY`) for trends with Wilson intervals.
- **Invocation:** recall-shaped tasks in Claude Code and in Cortex, with only the always-loaded line. Should-fire cases are paired with near-misses, such as "search this repository's code", which should use `rg`. Reported as k/n with an interval.
- **Answer probe:** a Haiku searcher answers each golden question. A script checks the expected key string (a PR number, a date, a setting) and the pointer. A Tier 3 judge is added only for a question no regex can grade.
- **The golden set grows from real misses, through the retro loop.** Each retro's fix PR adds a row, so the set fills with questions that actually failed. The retro loop is below.
- **Regression gate:** a PR that changes the extractor or ranking must not lower recall@5 on either golden set. The private result goes in the PR body. It applies to every retro fix PR.

### Retros: every miss gets a root cause

Noah, 2026-12-12: "I would prefer if you were reviewing every time a direct call gets made for the data from the raw files or there's a db miss and a direct search finds the answer ... to trigger immediate retros with the root cause identified and immediately fixed via pr." This replaces `/borg-recall-label` and its human labelling: nobody labels a miss, the retro fixes it.

- **Triggers.** Each is written to `<state>/recall-eval/misses.jsonl` (private, never committed), with a `signature` that dedupes repeats of the same miss:
  - a `deny`;
  - an override under `BORG_RECALL_DENY=0`;
  - a zero-hit query, even after OR relaxation;
  - a reworded re-query: a second query within 2 minutes with no `show` between;
  - a direct search that finds what recall missed: a `deny` or a hand-run search after a `query` in the same session, with the answer found.
- **Start.** Same session, at turn end. Noah chose this on 2026-12-12 over a headless timer and over a Queen-spawned retro.
  - A Stop hook sees an unreviewed miss from this session and has the session spawn a background retro nanoprobe.
  - At most 2 retros per session, deduped by miss `signature`.
  - Misses that never got a retro (Cortex, a closed session) show on `borg link` for the Queen.
- **The retro.**
  - Reproduce the miss.
  - Classify the root cause: not archived; not indexed, or a stale sync; the extractor drops that content; tokenizing; ranked below the top 5; query terms; deny message unclear.
  - Open a fix PR.
  - Add a `golden.jsonl` row so the miss stays fixed. Fields: `id`, `q` (the original words), `expect` (the pointers that answered it), `key` (an optional regex for the answer probe, such as a PR number), `miss` (the trigger), `repo`, `retro` (date and PR).
- **The regression gate applies to every fix PR.** No drop in recall@5 on either golden set. A retro may change the extractor or ranking when its PR passes the gate.
- **Re-grade.** `borg recall eval` runs after each fix and weekly under launchd. A briefing line appears only when recall@5 or MRR fell against the last run.

### Build order

Five PRs, each acceptance criterion in exactly one. Numbers are the criteria below, counted from 1.

- **R2a: schema and sync** (criteria 1-3).
- **R2b: query and the CLI** (criteria 4-6), stacked on R2a.
- **R2c: deny hook, usage and misses logs, `purge --all`** (criteria 8, 11), merged with R2b in the same release.
- **R2d: freshness check, the turn-end retro trigger, the day-7 review line** (criteria 9, 10, 12).
- **R2e: eval, golden sets and matched-set ranking** (criteria 7, 13).

## Acceptance criteria

- [ ] The schema matches this document. `meta.schema_version` and `meta.extractor_version` are set. Verify: test.
- [ ] Sync parses only appended bytes on growth, and does a full re-extract plus a `rewrite` event on a tail mismatch. Verify: tests with a counting extractor.
- [ ] Discovery lists only directories whose mtime moved. Verify: test with a spy on `os.scandir`.
- [ ] A tripped query deadline produces the window retry and a header that says so. A tripped sync deadline answers from the snapshot and reports stale files. Verify: tests.
- [ ] `borg recall bench --scale 1` and `--scale 16` on the real corpus meet the Bound column. Verify: output in the PR.
- [ ] A single term over 5% df (read from `term_df`) is refused with the match count and the newest 5, unranked, and logs a `refused` event. `term_df` is rebuilt by sync. Verify: tests.
- [ ] Matched-set ranking (b) passes its bench gate: top-5 parity with FTS5 bm25 on the golden set, and a lower time for a rare-AND-common query at 16 times than FTS5 rank (`california collect` took 9.73 ms). Verify: `borg recall bench` output in the PR. Until it passes, step 3 stays on FTS5 rank.
- [ ] The PreToolUse hook denies main-session Bash, Grep, Glob and Read on transcript JSONL and the archive dir, with the exact `borg recall` command in the reason, and logs a `deny` event. It passes subagents, nanoprobes, `borg recall` itself and `borg`/`drone` commands. It is registered in `HOOKS_JSON`. Verify: hook tests for each case, plus `build-plugin.sh` diff.
- [ ] The briefing shows the catalog check on a file-count gap, a stale sync, or a zero-row extraction from a non-empty archive, and shows nothing when healthy. Verify: tests, including a fixture extractor that yields zero rows.
- [ ] `bin/borg-memory-gate` computes the four numbers from organic calls only and reports them, with no PASS, WARN or FAIL kill path. A briefing line appears 7 days after the first organic call and stays until Noah marks the review done. Verify: a test with mixed organic, eval, subagent and cron lines, and a test that the line persists until marked.
- [ ] `usage.jsonl` gets `query`, `show`, `deny`, `refused`, `rewrite` and `rebuild` events, each call carrying `origin`. `borg recall stats` prints every metric listed above. `purge --all` removes the log and `misses.jsonl`. Each retro trigger writes a `misses.jsonl` row with a `signature`. Verify: tests.
- [ ] The retro loop runs on the misses criterion 11 writes. A Stop hook sees an unreviewed miss from its own session and has the session spawn a background retro nanoprobe, at most 2 per session and deduped by `signature`. Misses with no retro show on `borg link`. A retro reproduces the miss, classifies the root cause, opens a fix PR and adds a `golden.jsonl` row. Verify: tests on the Stop-hook trigger, the dedupe and the cap, plus one live retro PR linked in the PR.
- [ ] `borg recall eval` grades the private golden set, prints recall@5 and MRR, and appends to the eval history. The invocation and answer harnesses are registered in `evals/ledger.json` with their tiers. Verify: a run pasted in the PR, plus the ledger check.

## Non-Goals

- No ranking tuning outside a retro. A retro may change ranking when its fix PR passes the regression gate (no drop in recall@5 on either golden set). This replaces "no ranking tuning until the golden set has at least 30 questions", which conflicts with fixing a miss immediately.
- No embeddings or vector index.
- No full rebuild on the query path.
- No usage data sent off the machine, and none in the disposable catalog.
- No markdown in the catalog until R3's usage gate passes.
- No PostToolUse nudge, and no prompt injection (Option E).
- No claim that recall cuts the token bill.

## Alternatives Considered

- **Whole-file re-extract on every change (the reviewed design).** Replaced by APPEND with a tail fingerprint. The 137 MB transcript costs 990 ms to parse and 871 to 1,669 ms to rewrite, against 74 to 78 ms for a 40-row append.
- **Walking the whole tree each call.** Replaced on the query path by directory-mtime discovery: 3 to 12 ms against 115 to 150 ms today, and an estimated 1.5 s by December 2027. The walk stays in the detached hook sync.
- **One FTS5 table with UNINDEXED columns (the probe's shape).** Rejected because deleting one file's rows scans the whole table, since FTS5 columns take no secondary index.
- **Contentless FTS5.** Rejected because `snippet()` needs the text, and deletes need the original values.
- **No deadline, trusting precise queries.** Rejected: a one-word query takes 251 ms at a year's volume and grows linearly after that. The deadline stays as a backstop, not the answer.
- **A live `fts5vocab` lookup per query term.** Rejected because it is linear in the corpus (`collect` took 4.31 ms at 16 times). Document frequencies are cached in `term_df` at sync instead, and a full vocabulary scan at today's volume took 0.05 s for 20,989 terms.
- **A df-pruning planner: drop terms over 5% df, rank the rest.** Tested and rejected. Top-5 overlap with the unpruned query was 0 to 1 of 5, because dropping a term drops the AND and changes the query's meaning, and `pr merge` got slower (27.6 to 37.8 ms). An all-common query falling back to the newest 5 takes 0.03 to 0.09 ms, which is the refusal that survived into step 2. Pruning a term from a multi-word query is out.
- **Nanoprobe only, with no catalog.** Rejected as the default. The probe (n=10, Haiku searchers) measured the `rg` arm at the right source 5 of 10 and correct 5 of 10, 6.0 calls and 721K input tokens per question, against the FTS arm at 9 of 10, 6 of 10, 2.9 calls and 438K. Cortex never delegates search to a subagent unprompted. Estimated at 55 to 65% of the benefit. It survives as a multi-hop wrapper over `borg recall`.
- **A PostToolUse nudge and Option E, then wait and see.** Rejected: cairn's adoption by prose and nudge never reached compliance, and its injection fired 98.9% of the time with no value. The deny hook replaces both.
- **Waiting for usage evidence before wiring adoption.** Rejected. The value is already asserted, so the hook ships with R2 and the usage log measures it, instead of making the hook the reward for a passing usage test.
- **One database per month.** Rejected because it multiplies files and needs merge logic to rank across them.
- **An LLM judge on every call.** Rejected on cost and on the tier rules. Scheduled golden-set evals plus implicit signals cover it.

## Open items

- **The R1b canary (#652) walks the tree inside the briefing.** It is a walk plus one `lstat` per transcript, measured at 123 to 149 ms on 1,658 transcripts. That is fine today, but it grows to an estimated 1.5 s by December 2027. Before then, the sweep (already detached) should write the unarchived count into its stamp, so the briefing reads one file. This goes in #652's follow-up issue, not a merge blocker.
- **The 80-times figures are linear extrapolation**, and matched-set ranking (b) is unmeasured. Both are marked so in the table and the acceptance criteria.
- **The deny block is unverified in Cortex.** A live Cortex deny, with the exact command in the reason, is a follow-up before Cortex numbers count.
- The retention policy from the parent is still due before December 2027. The catalog is 604 MB at a year's volume.
