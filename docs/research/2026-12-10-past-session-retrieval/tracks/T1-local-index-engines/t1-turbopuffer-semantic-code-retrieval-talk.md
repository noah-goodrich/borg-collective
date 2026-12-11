# Source Record: Kuba Rogut (turbopuffer), "Benchmarking semantic code retrieval on Claude Code", AI Engineer Europe 2026

- **Full citation:** Rogut, Kuba. Talk at AI Engineer Europe 2026, talk page with summary. Read 2026-12-10.
- **URL:** https://ai.engineer/talks/zKk7sDMGDEQ-benchmarking-semantic-code-retrieval-on-claude
- **Date accessed:** 2026-12-10
- **Evidence level:** vendor-affiliated small experiment (50 tasks, ContextBench annotations)
- **Perspective:** practitioner/vendor
- **Track:** T1 local index engines

## Verified Quote(s)

1. "Retrieval precision and recall are not answer accuracy or task completion."
2. Illustrative trace: grep-based discovery used "about 6,000 tokens" (slide: 6,314 tokens for repeated grep and reads versus 424 for indexed retrieval).

Facts (from the page summary): stock Claude Code file precision ~65%, windowed reads plus semantic search ~87%, but windowed reads alone also improved precision; stock Claude Code had the highest file recall; Claude Code gained less than Cursor, possibly because it struggled to decide when to use the semantic tool or how to phrase queries.

## Key finding

The biggest measured precision gain came from bounding how much each read returns (windowed reads), with semantic search adding on top; recall did not improve and dropped slightly. For past-session retrieval this points at output shaping (bounded snippets, pointer-then-fetch) as at least as important as the ranking engine. Code-task benchmark, not conversation recall; vendor sells vector search.

Access status: live
