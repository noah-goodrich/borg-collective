# Anthropic: Managing context on the Claude Developer Platform (memory tool, context editing)

- Citation: Anthropic / Claude blog, "Managing context on the Claude Developer Platform", 2025-09-29
- URL: https://claude.com/blog/context-management (redirected from https://www.anthropic.com/news/context-management)
- Accessed: 2026-12-10
- Perspective: institutional/vendor

## Verbatim quotes

- "combining the memory tool with context editing improved performance by 39% over baseline."
- "Context editing alone delivered a 29% improvement."
- "while reducing token consumption by 84%." (100-turn web search evaluation)
- The memory tool "enables Claude to store and consult information outside the context window through a file-based system"
- Claude works in "a dedicated memory directory stored in your infrastructure."

## Relevance

Vendor-internal evidence that a file-based out-of-context tier plus clearing stale tool results in context improves agentic task performance and cuts tokens. Supports the tiered shape (small in-context working set, files outside) with files as the store. Internal eval, no public methodology, so treat as directional.
