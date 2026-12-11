# MemGPT: Towards LLMs as Operating Systems

- Citation: Charles Packer, Sarah Wooders, Kevin Lin, Vivian Fang, Shishir G. Patil, Ion Stoica, Joseph E. Gonzalez. arXiv:2310.08560, 2023-10-12 (rev. 2024-02-12)
- URL: https://arxiv.org/abs/2310.08560
- Accessed: 2026-12-10
- Perspective: academic

## Verbatim quotes

- Abstract: "virtual context management, a technique drawing inspiration from hierarchical memory systems in traditional operating systems"
- Abstract: "provide the appearance of large memory resources through data movement between fast and slow memory."
- Abstract: "evaluate our OS-inspired design in two domains."

## Relevance

Origin of the core (in-context) vs external (recall/archival) tier split for agents. The tiering idea transfers directly: a small always-in-context tier plus large out-of-context storage paged in on demand. The paper's mechanism relies on the agent itself issuing memory function calls; later evidence (cards 13, 28) suggests tool-driven paging works when the tools are familiar filesystem operations and fails when the agent must decide to invoke an unfamiliar retrieval step. Letta, MemGPT's successor, has since moved its memory into git-tracked markdown files (card 14).
