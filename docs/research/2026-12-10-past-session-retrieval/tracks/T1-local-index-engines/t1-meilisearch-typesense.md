# Source Record: Meilisearch known limitations; Typesense system requirements

- **Full citation:** Meilisearch docs, "Known limitations"; Typesense docs, "System Requirements". Read 2026-12-10.
- **URL:** https://www.meilisearch.com/docs/learn/resources/known_limitations ; https://typesense.org/docs/guide/system-requirements.html
- **Date accessed:** 2026-12-10
- **Evidence level:** vendor documentation
- **Perspective:** institutional/vendor (server comparator)
- **Track:** T1 local index engines

## Verified Quote(s)

Meilisearch:
1. "Meilisearch can index a maximum of 65535 positions per attribute."
2. "Any words exceeding the 65535 position limit will be silently ignored."
3. "The maximum number of terms taken into account for each search query is 10."

Typesense:
4. "you'd typically need `2X-3X MB` RAM to index the data in Typesense"
5. "it stores the entire search index in-memory"
6. "these unindexed fields will be stored on disk and not count towards RAM usage."

## Key finding

Both are long-running servers with good faceting, typo tolerance and filters, which is the "server" end of the spectrum. Meilisearch silently drops words past 65,535 positions per attribute, so an un-chunked long transcript would be truncated without error, and only the first 10 query terms count. Typesense holds the index in RAM at roughly 2 to 3x the indexed text, which for even a 20% normalized slice of a 2 GB corpus is roughly 1 GB of resident memory. Neither offers anything for this use case that FTS5 plus SQL columns lacks, other than typo tolerance and a REST API, and both add a daemon.

Access status: live
