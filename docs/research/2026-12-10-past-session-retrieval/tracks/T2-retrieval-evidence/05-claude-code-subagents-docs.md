# Source: Claude Code docs, "Subagents"

**Citation:** Anthropic. "Create custom subagents." Claude Code documentation, accessed 2026-12-10 (living document).
**URL:** https://code.claude.com/docs/en/sub-agents
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor (official documentation)
**Vendor interest:** Low to medium; describes mechanics.

## Verbatim quotes

Location: overview.

> Each subagent runs in its own context window with a custom system prompt, specific tool access, and your permission rules.

> Use one when a side task would flood your main conversation with search results, logs, or file contents you won't reference again

Location: built-in Explore subagent.

> A fast agent optimized for searching and analyzing codebases.

Location: cost and latency notes.

> A subagent that isn't a fork starts fresh and may need time to gather context.

> each subagent spends tokens of its own while it runs

## Relevance note

Official statement of the context-isolation mechanism and its cost. The docs (as fetched today) say Explore runs on the parent's model (Opus on a subscription), so an Explore fan-out over transcripts is not cheap by default; the docs separately suggest routing to Haiku to control cost. Confirms subagent spend counts against the same usage limits.
