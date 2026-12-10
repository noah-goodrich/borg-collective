# Source Card: Claude apps "Search and reference chats" (support article)

**Citation:** Anthropic. "Use Claude's chat search and memory to build on previous context." Claude Help Center article 11817273. Feature first announced August 2025 (Engadget/BGR coverage).

**URL:** https://support.claude.com/en/articles/11817273 ; https://engadget.com/ai/claude-can-now-reference-past-chats-if-you-want-it-to-211806343.html

**Date accessed:** 2026-12-10

**Perspective category:** Institutional/vendor

**Quote fidelity:** extracted by WebFetch summarizer; verify

## Verbatim quotes

1. "These searches use Retrieval-Augmented Generation (RAG) and will appear as tool calls during your conversations." (support article, chat search section)
2. "Individual project conversations (searches are limited to within each specific project)" (support article, scope list)
3. "Claude saves memory as a set of individual topics as you chat, rather than summarizing conversations after they end." (support article, current memory)
4. "This synthesis is updated every 24 hours and provides context for every new standalone conversation." (support article, legacy memory section, described as used by "A small number of Team and Enterprise organizations")

## Relevance note

Precedent from the same vendor on a different surface (claude.ai, not Claude Code). Past-chat search is exposed to the model as an on-demand tool call with visible citations, scoped per project, rather than auto-injected. The earlier "synthesize every 24 hours and inject into every conversation" design is now labeled legacy, replaced by topic-wise memory written during the chat. This is vendor evidence that (a) on-demand tool retrieval is the chosen interface for raw history and (b) a periodic whole-history summary injected everywhere was moved away from. No effectiveness numbers are published.
