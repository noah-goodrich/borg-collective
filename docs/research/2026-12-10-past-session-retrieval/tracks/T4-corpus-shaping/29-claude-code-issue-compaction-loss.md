# Claude Code issue #29890: Context compaction loses critical working knowledge mid-session

- Citation: anthropics/claude-code GitHub issue #29890, opened 2026-03-01, closed "not planned" and locked
- URL: https://github.com/anthropics/claude-code/issues/29890
- Accessed: 2026-12-10
- Perspective: boots-on-the-ground

## Verbatim quotes

- "Claude Code loses critical working knowledge that was established earlier in the same session (or in memory files that were read but compacted away)."
- "Re-attempts approaches already known to fail"
- "Loses correct identifiers — column names, resource identifiers, and API parameters that were already discovered and used successfully are forgotten, leading to errors"
- "Forgets file-backed artifacts — scripts and tracker files created specifically to persist knowledge across compaction boundaries are forgotten"

## Relevance

Field report of what an LLM session summary (auto-compaction) drops: exact identifiers, known-failed approaches, and pointers to files written to survive compaction. These are exactly the needles later sessions search for ("which column name", "why did we drop Z"). Search results also surfaced several sibling issues (#3841, #10232, #10948, #22376) via a mirror site; only #29890 was read at source. Evidence that a digest written by the same summarization style as compaction will be weakest on exact strings and negative results, so those should be extracted mechanically, not summarized.
