# Source Card: "Claude-Mem Tested: Perfect Recall, but at a Cost of 5,200 Tokens Per Request"

**Citation:** Choudhary, Ishank. HackerNoon, 2026-11-18 (originally Medium).

**URL:** https://hackernoon.com/claude-mem-tested-perfect-recall-but-at-a-cost-of-5200-tokens-per-request

**Date accessed:** 2026-12-10

**Perspective category:** Practitioner (small controlled experiment)

**Quote fidelity:** extracted by WebFetch summarizer; verify

## Verbatim quotes

1. "With memory it got it right 3 out of 3 times; without it, 0 out of 3." (results)
2. "Every request also carried about 5,200 extra tokens." (results)
3. "It cost more tokens than re-typing the rule." (results)
4. "claude-mem does the one thing it promises" (conclusion)

## Key numbers (from the article's table, via extractor)

- With memory: 3/3 correct, 126,307 context tokens, 3.3 exploration calls.
- No memory: 0/3 correct, 88,428 context tokens, 13.7 exploration calls.
- No memory, rule retyped by user: 3/3 correct, 65,739 context tokens.
- Per-request overhead in an empty project: +4,758 tokens with the MCP server only, +5,231 with the full install.

## Relevance note

The only controlled with/without measurement found for a Claude-Code-style memory plugin. n=3 per arm, one toy repo, a non-Claude model via OpenCode, so it is directional only. It shows the trade the user already measured in their own system: recall of a specific stated decision works, but the fixed per-request overhead (MCP tool schemas plus injected index) is paid on every turn, and a human restating the fact was cheaper. It also reports automatic capture was less reliable than explicit saves, echoing the user's lesson that capture quality, not retrieval, is the binding constraint.
