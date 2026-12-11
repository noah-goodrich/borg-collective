# Anthropic API pricing (summarization cost inputs)

- Citation: Anthropic, Claude Platform docs, "Pricing"
- URL: https://platform.claude.com/docs/en/about-claude/pricing
- Accessed: 2026-12-10
- Perspective: institutional/vendor

## Verbatim quotes

- Model table row: "| Claude Haiku 5.5 (for prompts up to 100,000 tokens) | $0.10 / MTok | $0.125 / MTok | $0.20 / MTok | $0.01 / MTok | $0.50 / MTok |"
- Model table row: "| Claude Haiku 4.5 | $1 / MTok | $1.25 / MTok | $2 / MTok | $0.10 / MTok | $5 / MTok |"
- Model table row: "| Claude Sonnet 5.5 | $2 / MTok | $2.50 / MTok | $4 / MTok | $0.10 / MTok<sup>2</sup> | $10 / MTok |"
- Batch: "The Batch API allows asynchronous processing of large volumes of requests with a 50 percent discount on both input and output tokens."
- Tokenizer: "This tokenizer produces approximately 30% more tokens for the same text."

## Derived estimate (reasoning, not measured)

Assume a digest pass reads the conversational text of one session after stripping tool_result bodies and snapshots, about 30k to 80k tokens, and writes about 1k tokens. Haiku 5.5 under 100k: roughly $0.003 to $0.009 per session; a full backfill of 1,644 transcripts roughly $5 to $15, half that via Batch. Haiku 4.5: roughly 10x that ($0.03 to $0.09 per session). Sessions whose stripped text exceeds 100k tokens pay the higher Haiku 5.5 tier or need chunking. The dominant cost is therefore not dollars but reliability and the moving part that schedules the call. Token counts per session are an assumption and should be measured on the real corpus.

## Relevance

Answers "measured costs of LLM summarization per session" only from list prices; no source in this track publishes a measured per-session digest cost for Claude Code transcripts. Card 27 gives Anthropic's own measured ingest cost for a comparable per-chunk LLM enrichment ($1.02 per million document tokens with caching).
