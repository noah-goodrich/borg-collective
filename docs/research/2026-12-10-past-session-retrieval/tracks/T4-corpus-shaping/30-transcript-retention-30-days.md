# Claude Code transcript retention (cleanupPeriodDays)

- Citation: Simon Willison, "Claude Code logs" note, simonwillison.net, 2025-10-22; plus Claude Code memory docs (card 03)
- URL: https://simonwillison.net/2025/Oct/22/claude-code-logs/
- Accessed: 2026-12-10
- Perspective: practitioner / boots-on-the-ground

## Verbatim quotes

- "Unfortunately Claude Code has a nasty default behavior of deleting these after 30 days!"
- "you can at least delay it for 274 years by adding this to your `~/.claude/settings.json` file," (followed by `"cleanupPeriodDays": 99999`)
- "I have a little vibe-coded tool for converting those into Markdown."

## Relevance

Retention is already tiered by the platform, in the wrong direction for this goal: raw transcripts are the cold tier the vendor deletes by default after 30 days, while only the distilled memory tier survives. Search results also show GitHub issues complaining of silent deletion and conflicting reports on whether 0 disables cleanup (not verified at source). A corpus that treats transcripts as source of truth must pin cleanupPeriodDays high or archive transcripts elsewhere (episodic-memory copies them, card 17). The default 30-day figure here comes from Willison and secondary reports; the official settings entry was not read in full.
