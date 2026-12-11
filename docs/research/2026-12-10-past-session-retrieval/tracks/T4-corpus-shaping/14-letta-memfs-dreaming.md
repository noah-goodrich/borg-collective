# Letta Code docs: MemFS and Memory & dreaming

- Citation: Letta, Letta Code documentation pages "MemFS" and "Memory & dreaming"
- URLs: https://docs.letta.com/letta-code/memfs ; https://docs.letta.com/letta-code/memory
- Accessed: 2026-12-10
- Perspective: institutional/vendor (MemGPT lineage)

## Verbatim quotes

- MemFS page: "MemFS is how a Letta agent works with its long-term memory."
- MemFS page: "Files at the memory root are loaded into the agent's system prompt on every turn."
- MemFS page: "Directories with their own `MEMORY.md` index stay out of context until they are needed."
- MemFS page: "Every memory edit is committed to the MemFS git repository."
- Memory page: "Dreaming uses background subagents to review recent conversations, consolidate useful lessons, and update memory"
- Memory page: "without interrupting your active work."
- Memory page: dreaming runs "after a set number of completed agent steps or when the context window is compacted."
- Memory page: "Keep durable knowledge in memory and store bulky datasets, archives, media, and project files elsewhere."
- Memory page: "keeping concise summaries and retrieval links in memory." (fragment)

## Relevance

The MemGPT team's current product converged on the same shape this track asks about: memory as git-tracked markdown files, a root tier always in context, subdirectories gated behind MEMORY.md indexes (progressive disclosure), and background consolidation triggered at compaction or after N steps rather than volunteered by the main agent. It also prescribes the hot/cold split: keep summaries plus retrieval links in memory, move bulk elsewhere. Vendor documentation, no accuracy numbers given.
