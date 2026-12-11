# Source: Penfield Labs, "We audited LoCoMo: 6.4% of the answer key is wrong and the judge accepts up to 63% of intentionally wrong answers"

**Citation:** Penfield (Penfield Labs). Substack, April 8, 2026. Audit repository referenced as github.com/dial481/locomo-audit.
**URL:** https://penfieldlabs.substack.com/p/we-audited-locomo-64-of-the-answer
**Mirror:** https://dev.to/penfieldlabs/we-audited-locomo-64-of-the-answer-key-is-wrong-and-the-judge-accepts-up-to-63-of-intentionally-33lg
**Date accessed:** 2026-12-10
**Perspective category:** Contrarian / boots-on-the-ground (a memory-product company auditing the benchmark)
**Vendor interest:** Medium. Penfield works on memory products; the article does not disclose a product interest.

## Verbatim quotes

Location: LongMemEval-S discussion.

> The entire test corpus fits in a single context window for most current models.

(Other findings reported in the article, not quoted verbatim here: 99 score-corrupting errors in 1,540 questions, 6.4%; the judge accepted 62.81% of intentionally wrong but topically similar answers.)

## Relevance note

Undercuts how much weight LoCoMo leaderboard gaps can carry, including the Letta 74.0% vs Mem0 68.5% comparison: a 6.4% wrong answer key and a lenient GPT-4o-mini judge put a noise floor under small differences. It also argues the popular conversational-memory benchmarks are small enough to fit in context, so they do not test the regime this study cares about (a corpus far larger than any context window). Single, self-published audit; not independently replicated.
