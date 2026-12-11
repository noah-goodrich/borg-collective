# Source: Anthropic, "How we built our multi-agent research system"

**Citation:** Hadfield, Jeremy; Zhang, Barry; Lien, Kenneth; Scholz, Florian; Fox, Jeremy; Ford, Daniel. Anthropic Engineering, June 13, 2025.
**URL:** https://www.anthropic.com/engineering/multi-agent-research-system
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor (internal eval numbers)
**Vendor interest:** High on the cost side (more tokens sold); the post states the cost plainly.

## Verbatim quotes

Location: "Benefits of a multi-agent system".

> outperformed single-agent Claude Opus 4 by 90.2% on our internal research eval

> token usage by itself explains 80% of the variance

> use about 15× more tokens than chats

Location: discussion of poor-fit domains.

> fewer truly parallelizable tasks than research

## Relevance note

Quantifies the subagent fan-out trade: large quality gains on breadth-first search tasks, at roughly 15x the tokens of a chat, with most of the gain explained by spending more tokens. For a "find one fact in past sessions" query, the payoff is context isolation (the main thread sees a short answer) rather than breadth. The eval is internal and unpublished, so the 90.2% cannot be checked.
