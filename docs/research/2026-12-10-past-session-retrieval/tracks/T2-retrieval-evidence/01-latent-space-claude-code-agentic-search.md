# Source: Latent Space podcast, "Claude Code: Anthropic's Agent in Your Terminal"

**Citation:** Cherny, Boris; Wu, Catherine; interviewed by Alessio Fanelli and swyx. Latent Space podcast transcript, May 7, 2025.
**URL:** https://www.latent.space/p/claude-code
**Secondary (Feb 1, 2026 restatement, not fetched; X returned HTTP 402):** https://x.com/bcherny/status/2017824286489383315 (reproduced in Japanese at https://zenn.dev/knowledgesense/articles/d015f1b810c05a)
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor (the tool's builder describing its own design)
**Vendor interest:** High. Anthropic sells tokens; agentic search spends more of them. The speaker also states the evidence was mostly informal.

## Verbatim quotes

Location: transcript section "Memory and the Future of Context" (around 00:45:30), Boris Cherny speaking.

> we tried very, very early versions of Claude actually used RAG

> it outperformed everything. By a lot.

> This was just vibes, so internal vibes.

> Just using regular code searching, you know, glob, grep, just regular code search.

> the code drifts out of sync.

> there's security issues because this index has to live somewhere

> at the cost of latency and tokens, you now have really awesome search without security downsides.

Zenn reproduction of the Feb 2026 post (Japanese translation, not the English original):

> Claude Codeの初期バージョンではRAGとローカルのベクトルDBを使用していたが、agentic searchの方が概ね優れていることがすぐに判明した。

## Relevance note

This is the primary statement of why Claude Code uses agentic grep/glob search instead of an embedding index. The stated reasons are index staleness ("drifts out of sync"), security/privacy of a stored index, and a quality judgment that was explicitly "vibes" plus unnamed internal benchmarks. The corpus was a live codebase, which changes constantly; a past-session archive is append-only and does not drift, so the staleness argument is weaker for it. The speaker names the price openly: latency and tokens. No published numbers back the claim.
