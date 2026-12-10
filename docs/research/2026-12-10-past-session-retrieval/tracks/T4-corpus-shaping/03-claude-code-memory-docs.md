# Claude Code docs: How Claude remembers your project (auto memory, MEMORY.md)

- Citation: Anthropic, Claude Code documentation, "How Claude remembers your project"
- URL: https://code.claude.com/docs/en/memory
- Accessed: 2026-12-10
- Perspective: institutional/vendor

## Verbatim quotes

- Section "How it works" (auto memory): "`MEMORY.md` acts as an index of the memory directory. Claude reads and writes files in this directory throughout your session, using `MEMORY.md` to keep track of what's stored where."
- Same section: "While auto memory is on, the first 200 lines or 25KB of `MEMORY.md`, whichever comes first, load at session start. Claude keeps `MEMORY.md` concise by moving detailed notes into separate topic files."
- Same section: "Claude Code doesn't load topic files such as `user_role.md` or `feedback_testing.md` at startup. Claude reads them on demand using its standard file tools when it needs the information."
- Same section: "Claude Code deletes old session transcripts after the [`cleanupPeriodDays`](https://code.claude.com/docs/en/settings-reference#cleanupperioddays) retention period, but excludes the memory files in the memory directory from that [retention sweep](https://code.claude.com/docs/en/claude-directory.md#cleaned-up-automatically)."
- CLAUDE.md sizing: "Imports help you organize a long file but don't reduce its context cost, because imported files load together with the CLAUDE.md that imports them." (paraphrase-free fragment of the Size bullet; full bullet begins "Size: target under 200 lines per CLAUDE.md file.")

## Relevance

The host tool already ships a two-tier index-plus-topic-files memory with a hard load cap (200 lines / 25KB), which is the progressive-disclosure pattern applied to memory. It also shows the platform's own retention split: transcripts are ephemeral (deleted after cleanupPeriodDays) while the distilled memory tier is kept. Any design that treats transcripts as the source of truth must override that default (see card 30). Also: @imports do not save context, so an index must be a pointer list, not an import list.
