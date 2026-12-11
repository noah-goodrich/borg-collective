# Claude Code docs: Hooks reference (PreCompact, SessionEnd, transcript_path)

- Citation: Anthropic, Claude Code documentation, "Hooks reference"
- URL: https://code.claude.com/docs/en/hooks
- Accessed: 2026-12-10
- Perspective: institutional/vendor

## Verbatim quotes

- Common input fields table: `transcript_path` is "Path to conversation JSON."
- Event table: PreCompact "Before context compaction"; PostCompact "After context compaction completes"; SessionEnd "When a session terminates"
- SessionEnd section: "SessionEnd hooks have a default timeout of 1.5 seconds. It applies when you exit, run `/clear`, or switch sessions with interactive `/resume`."
- SessionEnd section: "The overall budget rises automatically to match the highest per-hook `timeout` in your settings files, up to 60 seconds."
- SessionEnd section: "Timeouts set on plugin-provided hooks don't raise the budget."
- PreCompact input: "In addition to the [common input fields](#common-input-fields), PreCompact hooks receive `trigger` and `custom_instructions`."
- Decision-control table: SessionEnd and PostCompact have "No decision control. Used for side effects like logging or cleanup"

## Relevance

These are the two native trigger points for writing a derived per-session digest automatically (not volunteered by the agent): both receive the transcript path. Hard constraint: SessionEnd has a 1.5 s default budget (max 60 s, and plugin-provided hook timeouts do not raise it), so an LLM summarization pass cannot run inline in a plugin SessionEnd hook; it must be detached/queued or done lazily (e.g. at next SessionStart or by a batch job). PreCompact fires at the moment of maximal information loss in the live session, so it is the natural point to snapshot pre-compaction state.
