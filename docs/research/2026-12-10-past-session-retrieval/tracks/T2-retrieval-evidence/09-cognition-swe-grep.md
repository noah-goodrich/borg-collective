# Source: Cognition, "Introducing SWE-grep and SWE-grep-mini"

**Citation:** Pan, Ben; Baronio, Carlo; Tam, Albert; Marsella, Pietro; Jain, Mokshit; Chiu, Daniel; swyx; Alberti, Silas. Cognition blog, October 16, 2025.
**URL:** https://cognition.com/blog/swe-grep
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor (internal eval)
**Vendor interest:** High. Sells the subagent; eval set (Cognition CodeSearch Eval) is internal.

## Verbatim quotes

Location: motivation.

> spending >60% of their first turn just retrieving context

> polluting the context of the main agent was more detrimental than leaving some context out

> conserves context budget (and intelligence) for the main agent

Location: design.

> run 8 parallel tool calls (grep, glob search, reads, etc.) at each turn

Location: results.

> match the retrieval capabilities of frontier coding models, while taking an order of magnitude less time

Location: on embeddings.

> The embeddings can even be counterproductive, as the agent can give too much weight to irrelevant information.

## Relevance note

Vendor evidence for the subagent pattern specifically for search: a small, fast model doing parallel grep/glob/read and returning a short result. The key claim for this study is that context pollution in the main agent costs more than a missed item. It argues against embeddings on noise grounds. Note that its speed relies on special RL training and Cerebras serving, which a stock Claude Code subagent does not have.
