# Source Record: SQLite User Forum, "FTS5 Query times"

- **Full citation:** SpacedCowboy, "FTS5 Query times", SQLite User Forum, 2020-08-11. Read 2026-12-10.
- **URL:** https://sqlite.org/forum/info/0e154d2a826c0f61?t=h
- **Date accessed:** 2026-12-10
- **Evidence level:** single user report, no replies in capture
- **Perspective:** boots-on-the-ground (falsification search)
- **Track:** T1 local index engines

## Verified Quote(s)

1. "there's about 65k emails in there..."
2. `SELECT rowId FROM fts('th*') WHERE rowid IN (1,2,...,25);` "Time taken: 3.644571 secs"
3. `SELECT rowId, SNIPPET(...) FROM fts('th*') limit 25;` "Time taken: 0.134950 secs"

## Key finding

Result of a deliberate falsification search for "FTS5 is slow at scale". The only concrete datapoint read first-hand: a very short prefix query (`th*`, matching a huge share of the vocabulary) took 3.6 s on 65k emails when combined with a rowid filter, versus 0.13 s with LIMIT. Search results also surfaced 400 to 750 GB FTS5 databases hanging (not read first-hand; two orders of magnitude above this corpus). Conclusion: FTS5 slowness reports cluster around very broad prefix queries, huge match counts and very large databases; none found at the low-GB scale. Mitigation is query shape (minimum prefix length, LIMIT, prefix indexes via the `prefix=` option).

Access status: live
