# Source Record: "Parsing Claude Code's JSONL: patterns for a schema that keeps moving" (DEV) and community schema notes

- **Full citation:** tznthou, "Parsing Claude Code's JSONL: patterns for a schema that keeps moving", DEV Community; lin-guanguo, "claude session file schema" (llm-memory-research notes). Read 2026-12-10.
- **URL:** https://dev.to/tznthou/parsing-claude-codes-jsonl-patterns-for-a-schema-that-keeps-moving-2dcj ; https://lin-guanguo.github.io/llm-memory-research/agent-cli/claude-session-file-schema/
- **Date accessed:** 2026-12-10
- **Evidence level:** practitioner experience reports (no official Anthropic schema exists)
- **Perspective:** boots-on-the-ground
- **Track:** T1 local index engines

## Verified Quote(s)

tznthou:
1. "The schema changes whenever the CLI updates, which is, at the current pace, almost daily."
2. "When a Claude Code session is resumed, the new JSONL file starts with copies of messages from the original session."
3. "The remedy is UUID-level dedup against what is already indexed."
4. "A bad line never kills the file. Skip it, count it, move on."
5. "Store message content verbatim and a handful of screenshots will outweigh thousands of text messages in the database."
6. Token usage was "roughly 2.3× higher than reality, measured across a few hundred real sessions." (one API response split into several assistant entries, each repeating `usage`)

lin-guanguo:
7. "File state snapshots for undo/revert functionality." (file-history-snapshot)
8. "Message queue operations for pending user input (including images)." (queue-operation)

## Key finding

A transcript indexer must be a whitelist extractor (keep known record types, archive or skip unknown ones, tolerate malformed lines), dedupe by message `uuid` because resumed sessions copy history into the new file, strip inline image base64, and expect the schema to drift with every CLI release. These are concrete normalization rules any engine choice inherits.

Access status: live
