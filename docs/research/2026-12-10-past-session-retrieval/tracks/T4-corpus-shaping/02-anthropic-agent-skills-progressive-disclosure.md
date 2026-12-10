# Anthropic: Equipping agents for the real world with Agent Skills

- Citation: Anthropic Engineering blog, "Equipping agents for the real world with Agent Skills", 2025-10-16
- URL: https://www.anthropic.com/engineering/equipping-agents-for-the-real-world-with-agent-skills
- Accessed: 2026-12-10
- Perspective: institutional/vendor

## Verbatim quotes

- Section on progressive disclosure: "At startup, the agent pre-loads the `name` and `description` of every installed skill into its system prompt."
- Same section: Claude will "load the skill by reading its full `SKILL.md` into context" (fragment)
- Same section: bundled files Claude can "choose to navigate and discover only as needed." (fragment)
- Same section: "This means that the amount of context that can be bundled into a skill is effectively unbounded."

## Relevance

Canonical vendor description of three-level progressive disclosure: always-loaded one-line metadata, a body loaded on relevance, and linked files loaded on demand. Maps directly onto a corpus shape of index line -> digest -> raw transcript. The same mechanism depends on the model deciding to load the next level; see card 28 (Vercel) for measured evidence that this decision is often not taken.
