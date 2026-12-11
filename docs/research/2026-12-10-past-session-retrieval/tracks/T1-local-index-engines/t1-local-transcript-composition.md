# Source Record: Local measurement, record composition of one Claude Code transcript

- **Full citation:** Local measurement by this track with the Grep tool (ripgrep, count mode) on one main-session transcript from the orchestrator's own project directory, Claude Code version field "2.1.300", session dated 2026-11-25.
- **URL:** local file under ~/.claude/projects/ (one main session JSONL, 1,925 lines; file name withheld from external use)
- **Date accessed:** 2026-12-10
- **Evidence level:** local measurement, n = 1 session, line counts only (bytes not measured: no shell in this track)
- **Perspective:** boots-on-the-ground (first-hand)
- **Track:** T1 local index engines

## Measurements (line counts, Grep count mode)

| pattern                         | lines |
|---------------------------------|------:|
| all lines                       | 1925  |
| "type":"attachment"             |  495  |
| ^{"type":"api-request*          |  172  |
| "type":"assistant"              |  250  |
| "type":"user"                   |  161  |
| "type":"tool_result"            |  184  |
| "type":"tool_use"               |  180  |
| "type":"thinking"               |  106  |
| "toolUseResult":                |  148  |
| human prompt, string content    |   10  |
| "type":"file-history-snapshot"  |    3  |

Observed record types at line start include: last-prompt, custom-title, agent-name, mode, permission-mode, atis-latch, file-history-snapshot, api-request-shape, api-request-blob, api-request. Attachment subtypes seen: hook_success, hook_system_message, hook_additional_context, environment, model, deferred_tools_delta (embeds JSON Schemas of tools), agent_listing_delta, mcp_instructions_delta, skill_listing, auto_mode.

Verbatim line prefixes (first characters of lines 37 and 38):
1. `{"type":"api-request-shape","sessionId":` ... `"shape":{"system":[{"type":"text","text":"You are Claude Code, Anthrop`
2. `{"type":"api-request-blob",` ... `"message":{"role":"user","content":[{"type":"text","text":"<system-reminder>\nCodebase and user instructions are shown below.`

## Key finding

In this session, human-typed prompts with string content were 10 of 1,925 lines (0.5%); attachments (hook output, tool schemas, skill and agent listings) were 26% of lines; the newer `api-request-shape`/`api-request-blob` records (9%) store the system prompt and injected CLAUDE.md/system-reminder text, which repeats across every session and is pure noise for retrieval. `toolUseResult` duplicates tool output already present in `tool_result` content. Signal-bearing records are: human prompts, assistant `text` blocks, `tool_use` inputs (commands, file paths, edit diffs, which carry identifiers), and selectively the head of `tool_result` outputs. Byte share is the more important number and is unmeasured; a one-line jq or Python pass over the corpus grouping bytes by record type would settle it.

Access status: local
