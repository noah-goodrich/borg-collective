# Source Card: Claude Code docs, "Explore the .claude directory" (application data and retention)

**Citation:** Anthropic. "Explore the .claude directory." Claude Code documentation, sections "Application data", "Cleaned up automatically", "Kept until you delete them", "Plaintext storage".

**URL:** https://code.claude.com/docs/en/claude-directory

**Date accessed:** 2026-12-10

**Perspective category:** Institutional/vendor

**Quote fidelity:** direct page text (full page returned by fetch)

## Verbatim quotes

1. "Claude Code deletes the files in the paths below once they're older than [`cleanupPeriodDays`], as long as it can safely determine the retention period. The default is 30 days and the minimum is 1; setting `0` fails with a validation error." (section "Cleaned up automatically")
2. "`projects/<project>/<session>.jsonl` | Conversation transcript: messages, tool calls, and tool results, plus the system prompt, tool definitions, and parameters of the requests Claude Code sent the model" (retention table)
3. "`projects/<project>/<session>/subagents/` | [Subagent] transcripts in the same format as the session transcript, removed with the parent session transcript when it ages out" (retention table)
4. "`projects/<project>/<session>.orphaned-<timestamp>-<suffix>.jsonl`, `projects/<project>/<session>.jsonl.superseded-<timestamp>` | A previous transcript for the session that Claude Code set aside instead of overwriting or deleting it. It doesn't appear in the session picker" (retention table)
5. "`history.jsonl` | Prompts you've typed, with timestamp and project path. Used for up-arrow recall, `Ctrl+R` history search, and `!` shell-command completion." (section "Kept until you delete them")
6. "**Auto memory**: the sweep doesn't delete the memory files in a project's [auto memory] directory, `projects/<project>/memory/`." (section "Cleaned up automatically")
7. "Transcripts and history are not encrypted at rest. OS file permissions are the only protection. If a tool reads a `.env` file or a command prints a credential, that value is written to `projects/<project>/<session>.jsonl`." (section "Plaintext storage")

## Relevance note

Establishes the retention facts the haystack depends on: transcripts (and their subagent sidecars) are swept at 30 days by default, so a year-old corpus exists only because retention was raised; `history.jsonl` (typed prompts only) is kept indefinitely and is a cheap, already-present index of what the user asked, keyed by project path and timestamp. Quote 4 shows Claude Code rewrites and sets aside transcripts (superseded/orphaned files), which any incremental indexer must handle (compare episodic-memory issue #193). Quote 7 matters for privacy: transcripts contain secrets in plaintext, so any derived index inherits that exposure and must stay local. Quote 2 also explains part of the 2 GB size: transcripts include system prompts and tool definitions, not just conversation.
