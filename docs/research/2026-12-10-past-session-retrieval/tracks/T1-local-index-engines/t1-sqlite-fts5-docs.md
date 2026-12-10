# Source Record: SQLite FTS5 Extension documentation

- **Full citation:** SQLite Consortium, "SQLite FTS5 Extension", sqlite.org official documentation, read 2026-12-10.
- **URL:** https://sqlite.org/fts5.html
- **Date accessed:** 2026-12-10
- **Evidence level:** vendor/institutional documentation (primary)
- **Perspective:** institutional
- **Track:** T1 local index engines

## Verified Quote(s)

Quotes were extracted through WebFetch from the page text; recheck against the live page before publication.

Index size (section on the `detail` option):
1. "In one test that indexed a large set of emails (1636 MiB on disk),"
2. "the FTS index was 743 MiB on disk with detail=full, 340 MiB with detail=column and 134 MiB with detail=none."
3. "for each term the FTS index records the rowid and column number only, omitting the term offset information." (detail=column)

Trigram tokenizer:
4. "The trigram tokenizer extends FTS5 to support substring matching in general, instead of the usual token matching."
5. "FTS5 tables that use the trigram tokenizer also support indexed GLOB and LIKE pattern matching."
6. "Substrings consisting of fewer than 3 unicode characters do not match any rows when used with a full-text query."

Porter / unicode61:
7. "It takes the output of some other tokenizer and applies the porter stemming algorithm to each token"
8. "By default, diacritics are removed from all Latin script characters."

External content and contentless:
9. "It is still the responsibility of the user to ensure that the contents of an external content FTS5 table"
10. "the 'rebuild' command may be used to completely discard the contents of the FTS index and rebuild it"
11. "As of version 3.43.0, also available are contentless-delete tables."
12. "Unless backwards compatibility is required, new code should prefer contentless-delete tables to contentless tables."

Ranking and query syntax:
13. "The better the match, the numerically smaller the value returned." (bm25)
14. "each column of the table may be assigned a different weight"
15. "A single phrase or NEAR group may be restricted to matching text within a specified column"
16. "If no N parameter is supplied, it defaults to 10." (NEAR)

Maintenance:
17. "This command merges all individual b-trees that currently make up the full-text index into a single large b-tree structure." (optimize)

## Key finding

FTS5 gives BM25 ranking with per-column weights, phrase, NEAR, prefix and column-filter queries, and three tokenizer families: unicode61 (default, word tokens), porter (stemming wrapper), trigram (arbitrary substring and indexed LIKE/GLOB, but no match under 3 characters). The one published size datapoint is an email corpus: index = 45% of source with detail=full, 21% with detail=column, 8% with detail=none (this excludes stored content; an external-content or contentless table avoids duplicating the text). External-content tables put sync on the application (triggers or a 'rebuild'), and contentless-delete tables (3.43+) allow deleting rows by rowid, which is the shape an incremental "re-index this changed file" loop needs. Field filters such as date, repository, session or role are not FTS features: they are ordinary columns (UNINDEXED or a side table) joined in SQL. Trigram index size was not quantified on the page.

Access status: live
