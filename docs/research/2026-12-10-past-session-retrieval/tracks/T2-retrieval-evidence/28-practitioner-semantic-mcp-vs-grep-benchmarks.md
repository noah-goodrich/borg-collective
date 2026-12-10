# Source cluster: practitioner benchmarks of semantic search tools vs grep in Claude Code

Three self-published measurements, grouped because each is small and author-run.

## A. Zilliz / Claude Context evaluation (vendor)

**Citation:** Zhang, Cheney. "Claude Context Quantitative Evaluation Analysis." Personal blog, September 12, 2025. Companion post on the Milvus blog, August 25, 2025.
**URLs:** https://zc277584121.github.io/ai-coding/2025/09/12/claude-context-evaluation-and-casestudy.html ; https://milvus.io/blog/why-im-against-claude-codes-grep-only-retrieval-it-just-burns-too-many-tokens.md
**Perspective:** Vendor (Zilliz builds Milvus and the Claude Context MCP server).

Verbatim (Milvus post):

> reduces token usage by 40% or more

> drowns you in irrelevant matches, burns tokens, and stalls your workflow

Numbers reported in the evaluation post (30 SWE-bench Verified instances): tokens 73,373 to 44,449 (-39.4%); tool calls 8.3 to 5.3; F1 tied at 0.40 for both.

## B. sverklo 60-task benchmark (practitioner, author of the competing tool)

**Citation:** Groshin, Nikita. "I benchmarked code retrieval for AI coding agents on 60 tasks." DEV Community, April 29 (2026).
**URL:** https://dev.to/nike-17/i-benchmarked-code-retrieval-for-ai-coding-agents-on-60-tasks-f9h
**Perspective:** Boots-on-the-ground / contrarian (author found his own tool lost on accuracy).

Verbatim:

> 60 hand-verified retrieval tasks across two real OSS codebases

> A tuned grep beat my MCP code-intelligence server on F1 by 9 points.

Numbers reported: F1 smart grep 0.67 vs MCP server 0.58; tokens per task 255 (MCP) vs 731 (smart grep) vs 15,814 (naive grep).

## C. turbopuffer talk, AI Engineer Europe 2026 (vendor)

**Citation:** Rogut, Kuba (turbopuffer). "Benchmarking semantic code retrieval on Claude." AI Engineer Europe 2026.
**URL:** https://ai.engineer/talks/zKk7sDMGDEQ-benchmarking-semantic-code-retrieval-on-claude
**Perspective:** Vendor (turbopuffer sells vector search).

Verbatim (page summary):

> about 87% of the files Claude Code read were needed, up from about 65% with default settings

Notes from the page: stock Claude Code had the highest file recall; the precision gain is partly from a 50-line read limit, not semantic search alone; token figures (6,314 vs 424) are a single illustrative trace.

**Date accessed (all):** 2026-12-10

## Relevance note

Consistent pattern across vendor and practitioner reports: semantic tools cut tokens and tool calls (roughly 40-55%) but do not reliably improve accuracy over well-used grep; stock agentic grep keeps the best recall. The largest effect in any of them is how grep output is shaped: naive grep used about 20x the tokens of "smart" grep (15,814 vs 731) on the same tasks. That points at output shaping (match limits, snippets, ranked file lists) as a bigger lever than the retrieval paradigm. All are small, author-run, and code-focused, not transcript-focused.
