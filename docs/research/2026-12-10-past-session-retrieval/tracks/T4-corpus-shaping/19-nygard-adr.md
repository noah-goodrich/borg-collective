# Documenting Architecture Decisions (ADRs)

- Citation: Michael Nygard, "Documenting Architecture Decisions", Cognitect blog, 2011-11-15
- URL: https://www.cognitect.com/blog/2011/11/15/documenting-architecture-decisions
- Accessed: 2026-12-10
- Perspective: practitioner (long-standing industry practice)

## Verbatim quotes

- "We will keep ADRs in the project repository under doc/arch/adr-NNN.md."
- "ADRs will be numbered sequentially and monotonically. Numbers will not be reused."
- "If a decision is reversed, we will keep the old one around, but mark it as superseded."
- "A new person coming on to a project may be perplexed, baffled, delighted, or infuriated by some past decision."

## Relevance

The established human answer to "why did we decide X / why did we drop Z": one small numbered file per decision, in the repo, with a status field, never rewritten, superseded explicitly. Stable decision ids are lightweight identifiers that checkpoints and transcripts can cite, turning "find the decision" into a filename lookup and "find where it was discussed" into a grep for the id. The supersede-not-delete rule is the file-native equivalent of Graphiti's invalidated-not-deleted facts (card 11).
