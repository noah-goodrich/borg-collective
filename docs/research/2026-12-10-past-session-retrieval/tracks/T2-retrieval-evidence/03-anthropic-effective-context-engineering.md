# Source: Anthropic, "Effective context engineering for AI agents"

**Citation:** Rajasekaran, Prithvi; Dixon, Ethan; Ryan, Carly; Hadfield, Jeremy. "Effective context engineering for AI agents." Anthropic Engineering, September 29, 2025.
**URL:** https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor
**Vendor interest:** Medium. Describes Anthropic's own product; no controlled numbers.

## Verbatim quotes

Location: "Context retrieval and agentic search" section, Claude Code hybrid model.

> files are naively dropped into context up front

> bypassing the issues of stale indexing

> runtime exploration is slower than retrieving pre-computed data

Location: long-horizon tasks, sub-agent architectures.

> returns only a condensed, distilled summary of its work

(The same passage says this summary is often 1,000-2,000 tokens.)

Location: closing guidance.

> do the simplest thing that works

## Relevance note

States Claude Code's design as a hybrid: small always-loaded files (CLAUDE.md; by analogy MEMORY.md) plus just-in-time grep/glob. The stated reason for no index is stale indexing, the same as the Latent Space interview. It explicitly concedes runtime exploration is slower than precomputed retrieval. It gives the subagent contract that matters for search fan-out: the subagent spends its own tokens and returns 1-2k tokens of distilled result. No numbers on retrieval quality.
