# Source Card: Claude Code docs, "How Claude remembers your project" (auto memory)

**Citation:** Anthropic. "How Claude remembers your project." Claude Code documentation, sections "CLAUDE.md vs auto memory", "Storage location", "How it works".

**URL:** https://code.claude.com/docs/en/memory

**Date accessed:** 2026-12-10

**Perspective category:** Institutional/vendor

**Quote fidelity:** direct page text (persisted full page, read by line)

## Verbatim quotes

1. "While auto memory is on, the first 200 lines or 25KB of `MEMORY.md`, whichever comes first, load at session start. Claude keeps `MEMORY.md` concise by moving detailed notes into separate topic files." (section "How it works", line ~561 of fetched text)
2. "Claude Code doesn't load topic files such as `user_role.md` or `feedback_testing.md` at startup. Claude reads them on demand using its standard file tools when it needs the information." (section "How it works")
3. "If the file is over a limit, the write still succeeds, but Claude Code returns an [error telling Claude to rewrite the index], because everything past the limit is dropped on the next load." (section "How it works")
4. "Each project gets its own memory directory at `~/.claude/projects/<project>/memory/`. The `<project>` path is derived from the git repository, so all worktrees and subdirectories within the same repo share one auto memory directory." (section "Storage location")
5. "Auto memory is machine-local. All worktrees and subdirectories within the same git repository share one auto memory directory. Files are not shared across machines or cloud environments." (section "Storage location")
6. "The main conversation's auto memory isn't loaded into [subagents]; the exception is a [fork]" (section "How it works")
7. "When Claude writes a memory file that begins with YAML frontmatter, Claude Code records the write time in a `modified` frontmatter field as an ISO 8601 timestamp." (section "How it works")

## Relevance note

Native auto memory is a two-tier, file-native design: a capped index (200 lines / 25KB) auto-injected at start, with topic files pulled on demand by ordinary Read/Grep. It is exactly the "index loaded, detail fetched" progressive-disclosure pattern that OSS tools re-implement with databases, but with plain markdown and no search engine. Its limits for this problem: it is per-repository (no cross-project recall), it holds only what the agent chose to write (volunteered capture, the pattern the user's own history found weak), it does not index transcripts, and search subagents do not see it. The hard cap and "dropped on the next load" behavior is a vendor-imposed answer to token bloat from auto-injection.
