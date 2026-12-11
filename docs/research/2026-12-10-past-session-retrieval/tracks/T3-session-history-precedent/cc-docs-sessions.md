# Source Card: Claude Code docs, "Manage sessions"

**Citation:** Anthropic. "Manage sessions." Claude Code documentation.

**URL:** https://code.claude.com/docs/en/sessions

**Date accessed:** 2026-12-10

**Perspective category:** Institutional/vendor

**Quote fidelity:** direct page text (full page returned by fetch)

## Verbatim quotes

1. "Each session's row is labeled with the first of these that exists: the name you set, the AI-generated session title, a conversation summary, or one of your prompts." (section "Use the session picker")
2. "`/` or any printable character other than `Space`, `j`, or `k` | Enter search mode and filter sessions. Paste a GitHub, GitHub Enterprise, GitLab, or Bitbucket pull or merge request URL to find the session that created it" (shortcut table, "Use the session picker")
3. "Use `Ctrl+W` to widen to all worktrees of the repository or `Ctrl+A` to widen to every project on this machine." (section "Where the session picker looks")
4. "The title is a short summary of your first prompt, written by a background request to the small/fast model, normally a Haiku-class model. A `claude -p` run you start directly from a shell or script doesn't get one." (section "Name your sessions")
5. "Claude Code leaves sessions created with [`claude -p`] or the [Agent SDK] out of the session picker and out of `claude --continue`." (section "/loop, -p, Agent SDK, and background sessions")
6. "Each line is a JSON object: a message, a tool use or result, a record of a request Claude Code sent the model, or a metadata entry. The entry format is internal to Claude Code and changes between versions, so scripts that parse these files directly can break on any release." (section "Where transcripts are stored")
7. "Change the 30-day retention | [`cleanupPeriodDays`]" (configuration table, "Where transcripts are stored")
8. "React to session events**: read the `transcript_path` field that [hooks] and [status line commands] receive as input. A `SessionEnd` hook can archive the transcript when a session ends." (section "Access conversations from scripts")
9. "If the option says that Claude can look up this conversation, you can still refer to earlier work in the new conversation." (section "The \"Resume this conversation?\" dialog")
10. "If the session was [compacted], Claude continues with the last compaction's summary, the messages that compaction left unsummarized, and every message since." (section "What a resumed session restores")

## Relevance note

This is the primary statement of the native recall surface. Native session recall is a human-facing picker: it labels and filters sessions by name, generated title (a Haiku summary of the first prompt), summary or prompt, with cross-project widening via Ctrl+A and PR-URL lookup. The docs do not say the CLI picker searches message bodies (contrast the VS Code changelog entry in cc-changelog-search.md). Nothing here gives the model itself a tool to search past sessions, except the unexplained dialog line in quote 9, which hints at some lookup capability whose mechanism is not documented on this page (open question). Quote 6 is load-bearing for any derived index: Anthropic explicitly warns the JSONL schema is internal and version-unstable and points script authors to `/export`, `claude -p --resume`, hooks' `transcript_path`, or the Agent SDK instead. Quote 8 shows Anthropic itself names a SessionEnd hook as the sanctioned archive trigger.
