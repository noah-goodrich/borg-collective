# Vercel: AGENTS.md outperforms skills in our agent evals

- Citation: Jude Gao, Vercel blog, 2026-01-27
- URL: https://vercel.com/blog/agents-md-outperforms-skills-in-our-agent-evals
- Accessed: 2026-12-10
- Perspective: practitioner; contrarian to on-demand progressive disclosure

## Verbatim quotes

- Results: "Baseline (no docs)" 53%; "Skill (default behavior)" 53%; "Skill with explicit instructions" 79%; "AGENTS.md docs index" 100%
- "In 56% of eval cases, the skill was never invoked."
- "We compressed it down to 8KB (an 80% reduction) while maintaining the 100% pass rate."
- "The agent knows where to find docs without having full content in context. When it needs specific information, it reads the relevant file from the `.next-docs/` directory."

## Relevance

The sharpest practitioner evidence on how progressive disclosure fails and succeeds. When the next level was gated behind the agent's decision to invoke a skill, the agent skipped it in 56% of cases and gained nothing over baseline. When a compact (8KB) always-loaded index of file pointers sat in context, the agent read the right files and hit 100%. For a session-history corpus: an index that is always present and points at files works; a retrieval step the agent must remember to call is unreliable. Mirrors the internal lesson that volunteered memory writes did not happen. Single vendor eval on Next.js tasks.
