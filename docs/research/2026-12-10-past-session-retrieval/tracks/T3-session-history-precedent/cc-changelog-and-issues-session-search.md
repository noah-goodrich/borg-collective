# Source Card: Claude Code changelog and GitHub issues on session search

**Citation:** (a) Anthropic. "Claude Code changelog." (b) anthropics/claude-code issue #33683, "[FEATURE] Cross-project full-text search in --resume", opened 2026-03-12, closed by author as duplicate of #30599 and #32655.

**URL:** (a) https://code.claude.com/docs/en/changelog (b) https://github.com/anthropics/claude-code/issues/33683 ; related requests (mirror titles only, not read in full): #30599 "Full-text search for conversation transcripts", #8701, #77523, #50344 via https://claudeissues.com/issue/30599-full-text-search-for-conversation-transcripts

**Date accessed:** 2026-12-10

**Perspective category:** Institutional/vendor (changelog) and Boots-on-the-ground (issues)

**Quote fidelity:** extracted by WebFetch summarizer; changelog read only for its first 100k of 1.6M characters (versions 2.1.334 to 2.1.341). Verify.

## Verbatim quotes

1. "[VSCode] Improved the session list in the new look: search also finds text in messages, and the menus have Delete for sessions and Archive Sessions for groups" (changelog, 2.1.339)
2. "Fixed transcript search in fullscreen mode sometimes reporting a match without scrolling to it" (changelog, 2.1.337) — this is in-session transcript view search (Ctrl+O), not cross-session.
3. "**Title-only search** — matches against `firstPrompt` in `sessions-index.json`, not the full prompt text" (issue #33683 body, author's description of CLI `--resume` search as of 2026-03)
4. "When a search query is passed to `--resume`, also search `history.jsonl` by full prompt text across all projects — not just the current directory's `sessions-index.json`." (issue #33683 body, the request)

## Relevance note

Shows that content search across past sessions has been a repeated user request (several issue numbers from 2025 into 2026) and that Anthropic's native answer so far is incremental and human-facing: the VS Code session list gained message-text search in 2.1.339, while the CLI picker was described by users (not docs) as metadata/title-only as of March 2026. No changelog entry found in the read window gives the model a tool to search past sessions. Limitation: only the newest ~6% of the changelog was scanned, so an older entry could exist; the CLI picker's current matching scope is not stated in the official docs.
