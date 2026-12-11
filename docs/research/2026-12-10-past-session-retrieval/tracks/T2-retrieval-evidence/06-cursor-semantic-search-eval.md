# Source: Cursor, "Improving agent with semantic search"

**Citation:** Heule, Stefan; Jia, Emily; Jain, Naman. Cursor blog, November 6, 2025.
**URL:** https://cursor.com/blog/semsearch
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor (published offline eval + online A/B)
**Vendor interest:** High. Cursor sells an indexed product and trained its own embedding model; Cursor Context Bench is private.

## Verbatim quotes

Location: offline evaluation results.

> Achieving on average 12.5% higher accuracy in answering questions (6.5%–23.5% depending on the model).

> We maintain an evaluation dataset, Cursor Context Bench, focused on retrieving information in codebases

Location: online A/B results.

> We see agent code retention increases by 0.3% when semantic search is available.

> This effect increases to 2.6% on large codebases with 1,000 files or more.

> We observed a 2.2% increase in dissatisfied follow-up user requests when semantic search was not available.

Location: conclusion.

> Our agent makes heavy use of grep as well as semantic search, and the combination of these two leads to the best outcomes.

> Semantic search is currently necessary to achieve the best results, especially in large codebases.

Location: embedding training.

> Our approach uses agent sessions as training data:

## Relevance note

The main published counter-claim to Claude Code's "grep only" position. The comparison is grep + semantic versus grep alone, not semantic versus grep, so it supports hybrid, not replacement. Offline gain is +12.5% average accuracy; online effects are small (0.3% retention overall, 2.6% on 1,000+ file repos). The embedding model is custom-trained on Cursor's own agent traces, which a local setup would not have. The benefit grows with corpus size, which is relevant to a 2 GB archive. No independent replication found.
