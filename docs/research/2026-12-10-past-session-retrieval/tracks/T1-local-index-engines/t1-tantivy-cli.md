# Source Record: quickwit-oss/tantivy-cli README

- **Full citation:** quickwit-oss/tantivy-cli GitHub README. Read 2026-12-10.
- **URL:** https://github.com/quickwit-oss/tantivy-cli
- **Date accessed:** 2026-12-10
- **Evidence level:** project documentation
- **Perspective:** institutional (maintainer org)
- **Track:** T1 local index engines

## Verified Quote(s)

1. "It provides indexing and search capabilities, and is suitable for smaller projects."
2. "The file must contain one JSON object per line."
3. "tantivy actually automatically starts merging segments."
4. README points to Quickwit and lnx for "a more complete solution around tantivy, you may use".

Facts: commands `new` (schema wizard), `index` (stdin NDJSON), `search`, `serve` (HTTP, port 3000), `bench`; `--infer-from-ndjson` schema inference; no releases shown in capture.

## Key finding

tantivy-cli takes NDJSON on stdin, which matches a "normalize transcripts to one JSON doc per turn, pipe in" pipeline, but it is positioned as a demo-grade front end ("smaller projects") with no visible release cadence. The tantivy library itself is mature (it powers Quickwit), and the practical tantivy routes for this problem are purpose-built tools (cass, ck) or Python bindings (as in t1-stanislas). No incremental delete-by-file workflow is documented for the CLI.

Access status: live
