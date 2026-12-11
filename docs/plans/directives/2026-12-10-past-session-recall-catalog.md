# Directive: Recall catalog design (R2)

*Filed: 2026-12-10 · Status: Proposed · Parent: 2026-12-10-past-session-recall.md*

**tl;dr** — The parent directive says what `borg recall` does but not how its database, sync and queries are built, how fast they must be, or how anyone will know whether it works. This document specifies all four. Every budget comes from a benchmark of the proposed schema on this machine at today's volume and at 16 times it (about a year at December's rate). Hard deadlines, not hope, keep every call under 1.5 s.

## Problem

- **The parent leaves R2's internals open.** It fixes the command, the output size and the extractor's whitelist. It does not name the tables, the sync algorithm, the query, a latency budget or a way to measure answer quality.
- **Two parts of the reviewed design do not hold up at a year's volume.** Measured on 2026-12-10:
  - Whole-file re-extract on every change: the largest transcript (137 MB) takes 990 ms to parse, and rewriting its 1,378 rows takes 871 ms today and 1,669 ms at 16 times.
  - A full walk of `~/.claude/projects` to find changes takes 115 to 150 ms today. The tree holds 4,780 files in 1,313 project directories, of which 1,658 are transcripts. Under 365-day retention it holds about 12 times as many transcripts by December 2027, and the walk grows with it, to an estimated 1.5 s. (Earlier runs the same day measured 0.8 to 1.3 s; three idle reruns did not reproduce that.)
- **Broad queries grow linearly with the corpus.** The one-word query `borg` takes 37 ms today (22,482 matches) and 1,274 ms at 16 times (359,712 matches).
- **Nothing yet records whether recall is used or right.** The parent's adoption triggers ("calls near zero", "nudges outnumber calls") need a log that does not exist.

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
- The usage log is evidence for the adoption and retirement decisions. That is why it lives in state, not in the disposable catalog. `borg recall purge --all` removes it too.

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
          caller's own session     -> skip (excluded anyway)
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
2. **Candidates.** The FTS5 top 200 by bm25 runs under a 250 ms deadline: `set_progress_handler` interrupts the statement. With filters the cap is 2,000.
3. **On interrupt,** the same query reruns on the newest 150,000 rows (`rowid > max - 150000`, about two months at today's rate). It measured 65 to 117 ms at 16 times and runs under its own 150 ms deadline. If that trips too, the newest five matches come back (0.6 ms). The header says which path answered and suggests adding a term or `--since`.
4. **Rerank and filter.**
   - Tool-call rows are down-weighted (bm25 × 0.5, since bm25 is negative).
   - The calling session and its subagents are excluded.
   - Date, repository and role filters apply here.
   - Each session keeps at most 2 hits.
5. **Snippets** for the final 5 only, cut to 300 characters.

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

### Performance budget

All figures are from `scratchpad bench2.py` on this Mac, 2026-12-10, Python's SQLite 3.53.4. The 16-times corpus is today's real rows copied 16 times. That scales every term's frequency evenly, so broad-query costs are an upper estimate.

| Step | Today | 16x | Bound |
|------|-------|-----|-------|
| zsh + Python start | 132-142 ms | same | fixed |
| discover + check | 14 ms | ~50 ms est. | sync |
| append a turn | 74 ms | 78 ms | sync |
| query p50 | 2.4 ms | 32 ms | 250 ms |
| query p95 | 18 ms | 370 ms | 250 ms |
| worst query | 37 ms | 1,274 ms | 250 ms |
| window retry | n/a | 65-117 ms | 150 ms |
| show | 0.15 ms | 0.23 ms | none |
| full rebuild | ~6 s | ~2 min | detached |
| database | 38 MB | 604 MB | policy |

- **Typical call:** about 265 ms at a year's volume: 140 ms startup, 14 ms discovery, 78 ms for one turn another session appended, and a 32 ms median query. It is about 190 ms when nothing changed since the last call. Today the same call takes about 230 ms, or 156 ms.
- **Hard ceiling:** 1.5 s on every call. Startup takes about 150 ms, the sync deadline is 500 ms, the query deadline 250 ms, the window retry under 150 ms, and snippets and rendering under 50 ms. The deadlines are code paths, so the ceiling holds at any corpus size.
- **Enforced four ways:**
  - The deadlines themselves.
  - Tier 1 tests: a tripped progress handler must produce the window retry, output must never exceed 5 hits or 2 KB, sync must parse only appended bytes, and discovery must list only changed directories.
  - `borg recall bench --scale N`, which reproduces this table on the real corpus and is required in any PR that changes the schema, extractor or ranking.
  - Runtime timings on every call. A briefing line appears when the p95 of the last 50 calls is over 1 s, or when more than 10% of them hit a deadline.

### Usage log: what gets recorded

Every call appends one line to `usage.jsonl`. Nothing leaves the machine. Query text is truncated to 200 characters.

```json
{"ev": "query", "ts": "2026-12-11T09:14:03Z",
 "call": "q7f3a", "session": "a1b2c3d4", "agent": "claude",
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
  - `nudge` (the PostToolUse hook saw a manual past-session grep);
  - `rewrite` (an in-place change was detected);
  - `rebuild`.
- `agent` is `claude`, `cortex` or `shell`, read from the calling environment.

### Quality: how we know the answers are good

`borg recall stats [--weeks N]` reads the log, with no model, and prints:

- **Adoption:** calls per week by agent, and nudges against calls. These drive the parent's triggers: adopt E at week 4 if calls are near zero or nudges outnumber calls, and retire after 8 weeks with no calls.
- **Zero-hit rate:** queries with no result even after OR relaxation.
- **Follow-through:** the share of queries followed by a `show` of one of their own pointers in the same session. The agent found something worth opening.
- **Opened rank:** the mean reciprocal rank of opened pointers. A good ranker puts the opened card first.
- **Reformulation:** a second query within 2 minutes with no `show` between them. The first query probably missed.
- **Grep after recall:** a `nudge` after a `query` in the same session. Recall did not satisfy, and the agent went back to the flashlight.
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
- **The golden set grows from real misses.** `borg recall stats --misses` lists zero-hit, reformulated and grep-after-recall queries as candidates. You label them, and the set grows to at least 30 before anyone tunes ranking, per the hillclimbing rules.
- **Regression gate:** a PR that changes the extractor or ranking must not lower recall@5 on either golden set. The private result goes in the PR body.

## Acceptance criteria

- [ ] The schema matches this document. `meta.schema_version` and `meta.extractor_version` are set. Verify: test.
- [ ] Sync parses only appended bytes on growth, and does a full re-extract plus a `rewrite` event on a tail mismatch. Verify: tests with a counting extractor.
- [ ] Discovery lists only directories whose mtime moved. Verify: test with a spy on `os.scandir`.
- [ ] A tripped query deadline produces the window retry and a header that says so. A tripped sync deadline answers from the snapshot and reports stale files. Verify: tests.
- [ ] `borg recall bench --scale 1` and `--scale 16` on the real corpus meet the Bound column. Verify: output in the PR.
- [ ] `usage.jsonl` gets `query`, `show`, `nudge`, `rewrite` and `rebuild` events. `borg recall stats` prints every metric listed above. `purge --all` removes the log. Verify: tests.
- [ ] `borg recall eval` grades the private golden set, prints recall@5 and MRR, and appends to the eval history. The invocation and answer harnesses are registered in `evals/ledger.json` with their tiers. Verify: a run pasted in the PR, plus the ledger check.

## Non-Goals

- No ranking tuning until the golden set has at least 30 questions.
- No embeddings or vector index.
- No full rebuild on the query path.
- No usage data sent off the machine, and none in the disposable catalog.
- No markdown in the catalog until R3's usage gate passes.

## Alternatives Considered

- **Whole-file re-extract on every change (the reviewed design).** Replaced by APPEND with a tail fingerprint. The 137 MB transcript costs 990 ms to parse and 871 to 1,669 ms to rewrite, against 74 to 78 ms for a 40-row append.
- **Walking the whole tree each call.** Replaced on the query path by directory-mtime discovery: 3 to 12 ms against 115 to 150 ms today, and an estimated 1.5 s by December 2027. The walk stays in the detached hook sync.
- **One FTS5 table with UNINDEXED columns (the probe's shape).** Rejected because deleting one file's rows scans the whole table, since FTS5 columns take no secondary index.
- **Contentless FTS5.** Rejected because `snippet()` needs the text, and deletes need the original values.
- **No deadline, trusting precise queries.** Rejected: a one-word query takes 1.27 s at a year's volume and grows linearly after that.
- **Rejecting broad terms up front from `fts5vocab` document counts.** Rejected because looking terms up requires Porter stemming in Python, which is more moving parts than one progress handler.
- **One database per month.** Rejected because it multiplies files and needs merge logic to rank across them.
- **An LLM judge on every call.** Rejected on cost and on the tier rules. Scheduled golden-set evals plus implicit signals cover it.

## Open items

- **The R1b canary (#652) walks the tree inside the briefing.** It is a walk plus one `lstat` per transcript, measured at 123 to 149 ms on 1,658 transcripts. That is fine today, but it grows to an estimated 1.5 s by December 2027. Before then, the sweep (already detached) should write the unarchived count into its stamp, so the briefing reads one file. This goes in #652's follow-up issue, not a merge blocker.
- The retention policy from the parent is still due before December 2027. The catalog is 604 MB at a year's volume.
